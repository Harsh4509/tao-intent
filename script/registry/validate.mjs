#!/usr/bin/env node
/**
 * Registry validation: cross-file invariants + independent recomputation of every
 * derivable value (typehash, role hashes, selectors, topic0). On success writes the
 * deterministic registry/index.json manifest (no timestamps/commits — regeneration
 * of unchanged sources must be byte-identical for the CI freshness gate).
 * Run via `make registry`.
 */
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const keccak = (s) => execFileSync("cast", ["keccak", s], { encoding: "utf8" }).trim();
const read = (p) => JSON.parse(readFileSync(join("registry", p), "utf8"));

const failures = [];
const check = (cond, msg) => { if (!cond) failures.push(msg); };
const isAddress = (v) => typeof v === "string" && /^0x[0-9a-fA-F]{40}$/.test(v);

const typehashes = read("contracts/typehashes.json");
const roles = read("contracts/roles.json");
const enums = read("contracts/enums.json");
const constants = read("contracts/constants.json");
const errors = read("contracts/errors.json");
const events = read("contracts/events.json");
const structs = read("contracts/structs.json");
const pkg = read("package.json");

// --- typehash: independent recomputation, and preimage types == struct layout ---
function typehashTypes(preimage) {
  return preimage
    .slice(preimage.indexOf("(") + 1, preimage.lastIndexOf(")"))
    .split(",")
    .map((f) => f.trim().split(" ")[0])
    .join(",");
}

const th = typehashes.ONCHAIN_ORDER_DATA_TYPEHASH;
check(keccak(th.preimage) === th.value, "typehash value does not recompute from preimage");
const preimageTypes = typehashTypes(th.preimage);
check(
  `(${preimageTypes})` === structs.InputOrderData.canonicalType,
  `typehash preimage types (${preimageTypes}) != structs.InputOrderData.canonicalType ${structs.InputOrderData.canonicalType}`,
);

const thV2 = typehashes.ONCHAIN_ORDER_DATA_TYPEHASH_V2;
check(thV2, "typehashes.json missing ONCHAIN_ORDER_DATA_TYPEHASH_V2");
if (thV2) {
  check(keccak(thV2.preimage) === thV2.value, "V2 typehash value does not recompute from preimage");
  check(thV2.value !== th.value, "V2 typehash collapsed onto the V1 typehash");
  const v2Types = typehashTypes(thV2.preimage);
  check(
    `(${v2Types})` === structs.InputOrderDataV2.canonicalType,
    `V2 typehash preimage types (${v2Types}) != structs.InputOrderDataV2.canonicalType ${structs.InputOrderDataV2?.canonicalType}`,
  );
}

// --- roles: hash == keccak(name), admin == zero ---
for (const [name, hash] of Object.entries(roles)) {
  if (name === "DEFAULT_ADMIN_ROLE") {
    check(/^0x0{64}$/.test(hash), "DEFAULT_ADMIN_ROLE must be bytes32(0)");
  } else {
    check(keccak(name) === hash, `role ${name} hash does not recompute`);
  }
}

// --- struct field counts (the shapes every consumer ABI-encodes) ---
const expectedFields = {
  InputOrderData: 14,
  OrderData: 13,
  SwapData: 5,
  SubtensorData: 5,
  InputOrderDataV2: 16,
  OrderDataV2: 15,
};
for (const [name, count] of Object.entries(expectedFields)) {
  check(structs[name], `structs.json missing ${name}`);
  if (structs[name]) check(structs[name].components.length === count, `${name} expected ${count} fields, got ${structs[name].components.length}`);
}

// --- errors/events: selectors and topics recompute; load-bearing entries exist ---
const errorsV2 = read("contracts/errors-v2.json");
const eventsV2 = read("contracts/events-v2.json");
for (const [file, table] of [["errors.json", errors], ["errors-v2.json", errorsV2]]) {
  for (const [name, e] of Object.entries(table)) {
    check(keccak(e.signature).slice(0, 10) === e.selector, `${file} error ${name} selector does not recompute`);
  }
}
for (const [file, table] of [["events.json", events], ["events-v2.json", eventsV2]]) {
  for (const [name, e] of Object.entries(table)) {
    check(keccak(e.signature) === e.topic0, `${file} event ${name} topic0 does not recompute`);
  }
}
const filledV2 = eventsV2.IntentFilled;
check(filledV2, "events-v2.json missing IntentFilled");
if (filledV2) {
  check(events.IntentFilled && filledV2.signature !== events.IntentFilled.signature, "V2 IntentFilled collapsed onto the V1 signature");
  check(filledV2.inputs[1]?.name === "payTo" && filledV2.inputs[1]?.indexed === true, "V2 IntentFilled payTo is not the indexed second argument");
  const order = structs.OrderDataV2?.canonicalType;
  check(filledV2.inputs[2]?.type === order, "V2 IntentFilled order type does not match OrderDataV2");
}
check(
  !events.IntentFilled.emitters.some((name) => name.endsWith("V2")),
  "a V2 settler is listed as an emitter of the V1 IntentFilled event",
);
const delivery = structs.InputOrderDataV2?.components ?? [];
check(delivery.at(-2)?.name === "deliveryBeneficiary" && delivery.at(-2)?.type === "bytes32", "InputOrderDataV2 deliveryBeneficiary");
check(delivery.at(-1)?.name === "deliveryEid" && delivery.at(-1)?.type === "uint32", "InputOrderDataV2 deliveryEid");
for (const required of ["FullSettler__InvalidOrderDataType", "FullSettler__FillDeadlineTooFar"]) {
  check(errors[required], `errors.json missing ${required}`);
}
for (const required of ["Open", "IntentFilled", "Refunded"]) {
  check(events[required], `events.json missing ${required}`);
}

// --- enums sanity ---
check(enums.SubtensorOperation?.AlphaStake === 1 && enums.SubtensorOperation?.TransferTao === 2, "SubtensorOperation numbering unexpected");

// --- chains/environments cross-refs ---
const sameAddress = (a, b) => a === null && b === null || a !== null && b !== null && a.toLowerCase() === b.toLowerCase();
const sameAddressSet = (a, b) => {
  if (a === null && b === null) return true;
  if (a === null || b === null || a.length !== b.length) return false;
  const norm = (xs) => [...xs].map((x) => x.toLowerCase()).sort();
  const left = norm(a);
  const right = norm(b);
  return left.every((v, i) => v === right[i]);
};

const chainFiles = readdirSync("registry/chains").filter((f) => f.endsWith(".json"));
const chainsById = {};
for (const f of chainFiles) {
  const c = read(join("chains", f));
  check(String(c.chainId) === f.replace(".json", ""), `chains/${f} chainId mismatch`);
  chainsById[c.chainId] = c;
  for (const key of ["fullSettlerV2", "rootSettlerV2", "taoAlphaSwapV2", "solverExecutorFactory", "solverExecutor", "wstFillCallBuilder", "wstTao", "wstAlphaRegistry", "gammaHelper"]) {
    check(Object.hasOwn(c.contracts, key), `chains/${f} contracts missing ${key}`);
  }
  for (const [key, value] of Object.entries({ ...c.contracts, usdc: c.tokens.usdc, settlementUsdc: c.settlement.usdc })) {
    if (value === null) continue;
    if (key === "solverExecutor") {
      check(
        Array.isArray(value) && value.length > 0 && value.every(isAddress),
        `chains/${f} solverExecutor must be a non-empty address array`,
      );
      if (Array.isArray(value)) {
        const lower = value.map((a) => a.toLowerCase());
        check(new Set(lower).size === lower.length, `chains/${f} solverExecutor lists a duplicate`);
      }
      continue;
    }
    check(isAddress(value), `chains/${f} ${key} is not an address: ${value}`);
  }
  if (c.roles.operational !== null) {
    for (const [role, holders] of Object.entries(c.roles.operational)) {
      check(Array.isArray(holders) && holders.every(isAddress), `chains/${f} operational role ${role} must be an address array`);
    }
  }
}
const envFiles = readdirSync("registry/environments").filter((f) => f.endsWith(".json"));
const claimed = [];
const envByName = {};
for (const f of envFiles) {
  const e = read(join("environments", f));
  envByName[e.env] = e;
  for (const id of e.chainIds) {
    check(chainsById[id], `environments/${f} references missing chain ${id}`);
    if (chainsById[id]) check(chainsById[id].env === e.env, `chain ${id} env mismatch vs environments/${f}`);
    claimed.push(id);
  }
  if (e.settlementChainId !== null) check(chainsById[e.settlementChainId], `environments/${f} settlement chain ${e.settlementChainId} missing`);
  if (e.subtensorChainId !== null && e.settlementChainId !== null && chainsById[e.subtensorChainId] && chainsById[e.settlementChainId]) {
    const sub = chainsById[e.subtensorChainId].contracts;
    const settle = chainsById[e.settlementChainId].contracts;
    check(
      sameAddress(sub.solverExecutorFactory, settle.solverExecutorFactory),
      `env ${e.env}: solverExecutorFactory must match on subtensor ${e.subtensorChainId} and settlement ${e.settlementChainId}`,
    );
    check(
      sameAddressSet(sub.solverExecutor, settle.solverExecutor),
      `env ${e.env}: solverExecutor must match on subtensor ${e.subtensorChainId} and settlement ${e.settlementChainId}`,
    );
  }
}
for (const c of Object.values(chainsById)) {
  const env = envByName[c.env];
  if (!env) continue;
  const onSubtensor = env.subtensorChainId === c.chainId;
  const onSettlement = env.settlementChainId === c.chainId;
  if (!onSubtensor) {
    check(c.contracts.wstFillCallBuilder === null, `chain ${c.chainId} wstFillCallBuilder is Subtensor-only`);
    check(c.contracts.taoAlphaSwapV2 === null, `chain ${c.chainId} taoAlphaSwapV2 is Subtensor-only`);
    check(c.contracts.gammaHelper === null, `chain ${c.chainId} gammaHelper is Subtensor-only`);
  }
  if (!onSubtensor && !onSettlement) {
    check(c.contracts.solverExecutorFactory === null, `chain ${c.chainId} solverExecutorFactory belongs on Subtensor and its settlement chain`);
    check(c.contracts.solverExecutor === null, `chain ${c.chainId} solverExecutor belongs on Subtensor and its settlement chain`);
  }
}
check(claimed.length === Object.keys(chainsById).length, "environment membership does not cover all chains exactly once");
for (const c of Object.values(chainsById)) {
  check(chainsById[c.settlement.chainId], `chain ${c.chainId} settlement.chainId ${c.settlement.chainId} has no chain file`);
}

// --- FullSettler ABI must expose the typehash getter (FE/solver preflight reads it) ---
const fullSettlerAbi = read("contracts/abis/FullSettler.json");
check(
  fullSettlerAbi.some((e) => e.type === "function" && e.name === "ONCHAIN_ORDER_DATA_TYPEHASH"),
  "FullSettler ABI missing ONCHAIN_ORDER_DATA_TYPEHASH getter",
);
for (const name of ["FullSettlerV2", "OftFullSettlerV2", "TaoFullSettlerV2", "RootSettlerV2"]) {
  const abi = read(`contracts/abis/${name}.json`);
  check(Array.isArray(abi) && abi.length > 0, `${name} ABI missing`);
}
const fullSettlerV2Abi = read("contracts/abis/FullSettlerV2.json");
check(
  fullSettlerV2Abi.some((e) => e.type === "function" && e.name === "ONCHAIN_ORDER_DATA_TYPEHASH"),
  "FullSettlerV2 ABI missing ONCHAIN_ORDER_DATA_TYPEHASH getter",
);

if (failures.length) {
  console.error(`validate: ${failures.length} FAILURE(S)`);
  for (const f of failures) console.error(`  - ${f}`);
  process.exit(1);
}

// --- deterministic manifest ---
const files = {};
const walk = (dir) => {
  for (const entry of readdirSync(join("registry", dir || "."), { withFileTypes: true })) {
    const rel = dir ? `${dir}/${entry.name}` : entry.name;
    if (entry.isDirectory()) walk(rel);
    else if (entry.name !== "index.json") {
      files[rel] = createHash("sha256").update(readFileSync(join("registry", rel))).digest("hex");
    }
  }
};
walk("");
writeFileSync(
  "registry/index.json",
  JSON.stringify({ name: pkg.name, version: pkg.version, files: Object.fromEntries(Object.entries(files).sort()) }, null, 2) + "\n",
);
console.log(`validate: OK (${Object.keys(files).length} files hashed into index.json)`);
