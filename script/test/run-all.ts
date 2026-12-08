import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCENARIOS = [
  "s1-usdc-chain-mesh.ts",
  "aswap-rt-p30-p12-usdc-subnets.ts",
  "aswap-rt-p31-p19-usdc-tao-evm.ts",
  "aswap-rt-p32-p26-usdc-wtao.ts",
  "aswap-rt-p23-p11-wtao-subnets.ts",
  "aswap-rt-p16-tao-evm-subnets.ts",
  "aswap-p29-usdc-to-tao-substrate.ts",
  "aswap-p22-wtao-to-tao-substrate.ts",
  // intent-p13-p14 unstakes alpha; ensureAlphaStake() runs at start if balance is low
  "intent-p13-p14-subnet-out.ts",
  "intent-p20-p21-tao-evm-out.ts",
  "intent-p27-p28-wtao-out.ts",
  "intent-p34-p35-usdc-out.ts",
  "intent-p36-p43-tao-substrate-in.ts",
  "intent-p37-p44-subnet-in.ts",
  "intent-p38-p45-tao-evm-in.ts",
  "intent-p39-p46-wtao-in.ts",
  "intent-p40-p47-usdc-subtensor-in.ts",
  "intent-wst-tao-in.ts",
  "intent-wst-alpha-in.ts",
  "s2-refund.ts",
  "s3-fee-cap.ts",
] as const;

const scenariosDir = path.dirname(fileURLToPath(import.meta.url));
const jsNodeModules = path.join(scenariosDir, "../js/node_modules");
const testNodeModules = path.join(scenariosDir, "node_modules");

function testEnv(): NodeJS.ProcessEnv {
  const nodePath = [testNodeModules, jsNodeModules, process.env.NODE_PATH]
    .filter(Boolean)
    .join(path.delimiter);
  return { ...process.env, NODE_PATH: nodePath };
}

function runScenario(file: string): boolean {
  const scenarioPath = path.join(scenariosDir, "scenarios", file);
  console.log(`\n########## ${file} ##########\n`);
  const result = spawnSync("npx", ["tsx", scenarioPath], {
    stdio: "inherit",
    cwd: path.resolve(scenariosDir, "../.."),
    env: testEnv(),
  });
  return result.status === 0;
}

function main(): void {
  const failed: string[] = [];
  for (const file of SCENARIOS) {
    if (!runScenario(file)) {
      failed.push(file);
    }
  }

  console.log("\n========== Summary ==========");
  if (failed.length === 0) {
    console.log(`All ${SCENARIOS.length} scenarios passed.`);
    process.exit(0);
  }
  console.log(`Failed: ${failed.join(", ")}`);
  process.exit(1);
}

main();
