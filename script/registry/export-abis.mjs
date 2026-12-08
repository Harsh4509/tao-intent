#!/usr/bin/env node
/**
 * Registry export: ABIs, slim artifacts, struct layouts, and the error/event unions
 * for the contracts listed in script/ci/settler-abi-contracts.json.
 * Requires `forge build` output in out/. Run via `make registry`.
 */
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";

const CONTRACTS = JSON.parse(readFileSync("script/ci/settler-abi-contracts.json", "utf8")).contracts;
// V2 settlers publish their own ABI, events, and errors. `IntentFilled` has a second
// signature, and the shared unions are keyed by name, so these contracts stay out of
// registry/contracts/events.json and errors.json.
const V2_SETTLERS = [
  "FullSettlerV2",
  "OftFullSettlerV2",
  "TaoFullSettlerV2",
  "RootSettlerV2",
];
for (const name of V2_SETTLERS) {
  if (!CONTRACTS.includes(name)) throw new Error(`V2 settler ${name} missing from settler-abi-contracts.json`);
}
const STRUCT_HELPER = { file: "out/StructAbiHelper.sol/StructAbiHelper.json", fns: {
  inputOrderData: "InputOrderData",
  orderData: "OrderData",
  inputOrderDataV2: "InputOrderDataV2",
  orderDataV2: "OrderDataV2",
  swapData: "SwapData",
  subtensorData: "SubtensorData",
}};

const keccak = (s) => execFileSync("cast", ["keccak", s], { encoding: "utf8" }).trim();

/** Canonical ABI type, expanding tuples recursively (e.g. (address,uint32,...)[]). */
function canonicalType(input) {
  if (!input.type.startsWith("tuple")) return input.type;
  const inner = input.components.map(canonicalType).join(",");
  return `(${inner})${input.type.slice("tuple".length)}`;
}

const signature = (name, inputs) => `${name}(${inputs.map(canonicalType).join(",")})`;

/** JSON.stringify with lexicographically sorted object keys, for deterministic output. */
function stableStringify(value) {
  return JSON.stringify(sortKeys(value), null, 2) + "\n";
}
function sortKeys(value) {
  if (Array.isArray(value)) return value.map(sortKeys);
  if (value && typeof value === "object") {
    return Object.fromEntries(Object.keys(value).sort().map((k) => [k, sortKeys(value[k])]));
  }
  return value;
}

rmSync("registry/contracts/abis", { recursive: true, force: true });
mkdirSync("registry/contracts/abis", { recursive: true });

function absorb(bucket, contractName, kind, entry) {
  const sig = signature(entry.name, entry.inputs);
  const existing = bucket[entry.name];
  if (existing && existing.signature !== sig) {
    throw new Error(`${kind} name collision with different signature: ${entry.name} (${contractName})`);
  }
  if (!existing) {
    bucket[entry.name] = kind === "error"
      ? {
          signature: sig,
          selector: keccak(sig).slice(0, 10),
          inputs: entry.inputs.map((i) => ({ name: i.name, type: canonicalType(i) })),
          definedIn: [],
        }
      : {
          signature: sig,
          topic0: keccak(sig),
          inputs: entry.inputs.map((i) => ({ name: i.name, type: canonicalType(i), indexed: !!i.indexed })),
          emitters: [],
        };
  }
  const owners = kind === "error" ? bucket[entry.name].definedIn : bucket[entry.name].emitters;
  if (!owners.includes(contractName)) owners.push(contractName);
}

function collect(names) {
  const errors = {};
  const events = {};
  for (const name of names) {
    const artifact = JSON.parse(readFileSync(`out/${name}.sol/${name}.json`, "utf8"));
    writeFileSync(`registry/contracts/abis/${name}.json`, JSON.stringify(artifact.abi, null, 2) + "\n");
    for (const entry of artifact.abi) {
      if (entry.type === "error") absorb(errors, name, "error", entry);
      else if (entry.type === "event") absorb(events, name, "event", entry);
    }
  }
  for (const e of Object.values(errors)) e.definedIn.sort();
  for (const e of Object.values(events)) e.emitters.sort();
  return { errors, events };
}

const v1 = collect(CONTRACTS.filter((name) => !V2_SETTLERS.includes(name)));
const v2 = collect(V2_SETTLERS);
writeFileSync("registry/contracts/errors.json", stableStringify(v1.errors));
writeFileSync("registry/contracts/events.json", stableStringify(v1.events));
writeFileSync("registry/contracts/errors-v2.json", stableStringify(v2.errors));
writeFileSync("registry/contracts/events-v2.json", stableStringify(v2.events));

const helperAbi = JSON.parse(readFileSync(STRUCT_HELPER.file, "utf8")).abi;
const structs = {};
for (const entry of helperAbi) {
  if (entry.type !== "function" || !STRUCT_HELPER.fns[entry.name]) continue;
  const tuple = entry.inputs[0];
  structs[STRUCT_HELPER.fns[entry.name]] = {
    canonicalType: canonicalType(tuple),
    components: tuple.components.map((c) => ({
      name: c.name,
      type: canonicalType(c),
      ...(c.internalType && c.internalType !== c.type ? { internalType: c.internalType } : {}),
    })),
  };
}
const missing = Object.values(STRUCT_HELPER.fns).filter((s) => !structs[s]);
if (missing.length) throw new Error(`StructAbiHelper missing structs: ${missing.join(", ")}`);
writeFileSync("registry/contracts/structs.json", stableStringify(structs));

console.log(
  `export-abis: ${CONTRACTS.length} contracts, ` +
    `${Object.keys(v1.errors).length} v1 errors, ${Object.keys(v1.events).length} v1 events, ` +
    `${Object.keys(v2.errors).length} v2 errors, ${Object.keys(v2.events).length} v2 events, ` +
    `${Object.keys(structs).length} structs`,
);
