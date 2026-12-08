#!/usr/bin/env node
/**
 * Registry export: merges script/config/chains.json (hand-edited address SSOT, unchanged)
 * with script/config/chains.meta.json (hand-edited overlay) into registry/chains/<id>.json
 * and registry/environments/<env>.json. Run via `make registry`.
 */
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";

const chains = JSON.parse(readFileSync("script/config/chains.json", "utf8"));
const meta = JSON.parse(readFileSync("script/config/chains.meta.json", "utf8"));

const ADDRESS_RE = /^0x[0-9a-fA-F]{40}$/;

/** @param {string | string[] | null | undefined} value */
const roleHolders = (value) => {
  if (value == null) return [];
  if (Array.isArray(value)) return value.filter(Boolean);
  if (typeof value === "string" && value) return [value];
  throw new Error(`operationalRoles value must be a string or address array, got ${typeof value}`);
};

/**
 * operationalRoles.solver in chains.json is the full holder list and is published as-is.
 * A bare string or an empty array is rejected. Meta must not append extra solvers.
 * solverExecutor is a contract list published under contracts, not under roles.
 * Other roles stay one address in chains.json; meta may still list extra holders for those.
 *
 * @param {Record<string, string | string[]> | undefined} chainRoles
 * @param {Record<string, string | string[]> | null | undefined} metaRoles
 * @param {string} chainId
 * @returns {Record<string, string[]> | null}
 */
const mergeOperationalRoles = (chainRoles, metaRoles, chainId) => {
  if (!chainRoles && !metaRoles) return null;

  const chainOnly = { ...(chainRoles ?? {}) };
  delete chainOnly.solverExecutor;
  const metaOnly = { ...(metaRoles ?? {}) };
  delete metaOnly.solver;

  const out = {};
  if (chainRoles) {
    if (!Array.isArray(chainRoles.solver) || chainRoles.solver.length === 0) {
      throw new Error(`chain ${chainId} operationalRoles.solver must be a non-empty address array`);
    }
    const seenSolvers = new Set();
    for (const addr of chainRoles.solver) {
      if (typeof addr !== "string" || !ADDRESS_RE.test(addr)) {
        throw new Error(`chain ${chainId} operationalRoles.solver has invalid address: ${addr}`);
      }
      const key = addr.toLowerCase();
      if (seenSolvers.has(key)) throw new Error(`chain ${chainId} operationalRoles.solver lists duplicate ${addr}`);
      seenSolvers.add(key);
    }
    out.solver = chainRoles.solver;
  }

  const roleNames = new Set([...Object.keys(chainOnly), ...Object.keys(metaOnly)]);
  for (const role of roleNames) {
    if (role === "solver") continue;

    const holders = [];
    const seen = new Set();
    const add = (addr) => {
      const key = addr.toLowerCase();
      if (seen.has(key)) return;
      seen.add(key);
      holders.push(addr);
    };

    const primary = chainOnly[role];
    if (typeof primary === "string" && primary) add(primary);

    for (const addr of roleHolders(metaOnly[role])) {
      if (!primary || addr.toLowerCase() !== String(primary).toLowerCase()) add(addr);
    }

    if (holders.length) out[role] = holders;
  }

  return Object.keys(out).length ? out : null;
};

// Local-only chains (anvil) stay in chains.json for deploy scripts but are not
// published — no external consumer should ever pin localhost values.
const isLocal = (id) => meta.chains[id]?.env === "local";

/**
 * SolverExecutor may be deployed more than once. chains.json lists it on
 * operationalRoles.solverExecutor (one address or an array). The registry always
 * publishes an address array under contracts (or null).
 *
 * @param {string | string[] | null | undefined} value
 * @param {string} chainId
 * @returns {string[] | null}
 */
const solverExecutors = (value, chainId) => {
  if (value == null) return null;
  const list = Array.isArray(value) ? value : [value];
  if (list.length === 0) throw new Error(`chain ${chainId} solverExecutor must not be an empty array`);
  const seen = new Set();
  for (const addr of list) {
    if (typeof addr !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(addr)) {
      throw new Error(`chain ${chainId} solverExecutor has invalid address: ${addr}`);
    }
    const key = addr.toLowerCase();
    if (seen.has(key)) throw new Error(`chain ${chainId} solverExecutor lists duplicate ${addr}`);
    seen.add(key);
  }
  return list;
};

rmSync("registry/chains", { recursive: true, force: true });
rmSync("registry/environments", { recursive: true, force: true });
mkdirSync("registry/chains", { recursive: true });
mkdirSync("registry/environments", { recursive: true });

const chainIds = Object.keys(chains).filter((id) => !isLocal(id));
for (const id of chainIds) {
  const c = chains[id];
  const m = meta.chains[id];
  if (!m) throw new Error(`chains.meta.json missing entry for chain ${id}`);

  const out = {
    chainId: Number(id),
    name: m.name,
    shortName: m.shortName,
    env: m.env,
    explorer: m.explorer,
    native: m.native,
    contracts: {
      fullSettler: c.fullSettler,
      rootSettler: c.rootSettlerAddress,
      // V2 mesh, beside V1: its own root, because a root registers one settler per origin chain.
      // Missing keys stay null.
      fullSettlerV2: c.fullSettlerV2 ?? null,
      rootSettlerV2: c.rootSettlerV2Address ?? null,
      batchExecutor: c.batchExecutor,
      taoAlphaSwap: c.taoAlphaSwap ?? null,
      // taoAlphaSwapV2 is Subtensor-only. Missing keys stay null.
      taoAlphaSwapV2: c.taoAlphaSwapV2 ?? null,
      // CREATE2: factory and every SolverExecutor must match the settlement chain.
      // wstFillCallBuilder is Subtensor-only. wstTao and wstAlphaRegistry may be set on any chain.
      // Missing keys stay null — do not guess undeployed addresses.
      solverExecutorFactory: c.solverExecutorFactory ?? null,
      solverExecutor: solverExecutors(c.operationalRoles?.solverExecutor, id),
      wstFillCallBuilder: c.wstFillCallBuilder ?? null,
      wstTao: c.wstTao ?? null,
      wstAlphaRegistry: c.wstAlphaRegistry ?? null,
      // TaoGammaMintHelper is Subtensor-only (TaoFullSettlerV2 CALL target). Missing keys stay null.
      gammaHelper: c.gammaHelper ?? null,
    },
    tokens: {
      usdc: c.usdcAddress,
      wrappedNative: c.wETH ?? null,
    },
    settlement: {
      chainId: c.settlementChainId,
      usdc: c.settlementChainUsdcAddress,
    },
    uniswapV3: c.uniswapV3,
    layerZero: { eid: m.lzEid, ...c.layerZero },
    precompiles: m.precompiles,
    roles: {
      defaultAdmin: c.defaultAdmin,
      operational: mergeOperationalRoles(c.operationalRoles, m.operationalRoles, id),
    },
  };
  writeFileSync(`registry/chains/${id}.json`, JSON.stringify(out, null, 2) + "\n");
}

let envCount = 0;
for (const [env, cfg] of Object.entries(meta.environments)) {
  for (const id of cfg.chainIds) {
    if (!chains[String(id)]) throw new Error(`environment ${env} lists unknown chain ${id}`);
    if (meta.chains[String(id)].env !== env) {
      throw new Error(`chain ${id} env mismatch: environments says ${env}, chain meta says ${meta.chains[String(id)].env}`);
    }
  }
  if (env === "local") continue;
  writeFileSync(
    `registry/environments/${env}.json`,
    JSON.stringify({ env, ...cfg }, null, 2) + "\n",
  );
  envCount++;
}

const claimed = Object.values(meta.environments).flatMap((e) => e.chainIds.map(String)).sort();
const all = Object.keys(chains).sort();
if (JSON.stringify(claimed) !== JSON.stringify(all)) {
  throw new Error(`environment membership does not cover chains.json exactly: envs=[${claimed}] chains=[${all}]`);
}

console.log(`build-chains: ${chainIds.length} chains published (${all.length - chainIds.length} local skipped), ${envCount} environments`);
