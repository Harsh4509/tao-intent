// Quote API helpers and CLI
//
// More examples about how to use the quote response to build an intent can be found in this file:
// https://github.com/tao-com-official/tao-intent-solver/blob/a7147063f91be16a261dfd3519307d807503b8c9/tests/utils/quoter-helpers.ts#L376
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ethers } from "ethers";

export const DEFAULT_BASE_URL = "http://127.0.0.1:3000";
const MAX_INTENT_VALIDITY_SECONDS = 300;

function quoterUrlFromIntentEnv() {
    const mode = (process.env.INTENT_ENV ?? "testnet").trim().toLowerCase();
    if (mode === "mainnet") {
        return process.env.QUOTER_API_BASE_URL_MAINNET?.trim() ?? "";
    }
    return process.env.QUOTER_API_BASE_URL_TESTNET?.trim() ?? "";
}

function resolveBaseUrl(baseUrl) {
    const resolved =
        baseUrl ??
        (process.env.QUOTER_API_BASE_URL?.trim() ||
            quoterUrlFromIntentEnv() ||
            process.env.BASE_URL?.trim() ||
            DEFAULT_BASE_URL);

    if (typeof resolved !== "string" || resolved.trim().length === 0) {
        throw new Error(
            "Quote API base URL is not configured. Pass --base-url <url> or set QUOTER_API_BASE_URL_TESTNET / QUOTER_API_BASE_URL_MAINNET.",
        );
    }

    try {
        const url = new URL(resolved);
        return url.toString().replace(/\/$/, "");
    } catch {
        throw new Error(`Quote API base URL must be an absolute URL, got: ${resolved}`);
    }
}

function resolveQuoteEndpoint(baseUrl) {
    return `${resolveBaseUrl(baseUrl)}/api/v1/quotes`;
}

function describeFetchFailure(error) {
    const causeMessage =
        typeof error === "object" && error !== null && "cause" in error
            ? error.cause instanceof Error
                ? error.cause.message
                : typeof error.cause?.message === "string"
                  ? error.cause.message
                  : null
            : null;

    if (typeof causeMessage === "string" && causeMessage.length > 0) {
        return causeMessage;
    }

    if (error instanceof Error && error.message.length > 0) {
        return error.message;
    }

    return "request failed";
}

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const CHAINS_CONFIG_PATH = path.resolve(__dirname, "../config/chains.json");
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";
const NATIVE_TOKEN_SENTINEL = "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";
const ERC7930_VERSION = "0001";
/** EIP-7930 / ERC-7930 chain type: EVM account (20-byte address). */
const CHAIN_TYPE_EVM = "0000";
/** EIP-7930 / ERC-7930 chain type: Substrate account (32-byte AccountId). */
const CHAIN_TYPE_SUBSTRATE = "8080";

function assertU32(chainId) {
    if (!Number.isInteger(chainId)) {
        throw new Error(`chainId must be an integer, got: ${chainId}`);
    }

    if (chainId < 0 || chainId > 0xffffffff) {
        throw new Error(`chainId must fit in u32, got: ${chainId}`);
    }

    return chainId;
}

function assertEvmAddress(address, allowZero = false) {
    const hex = address.slice(2).toLowerCase();

    if (!/^[0-9a-f]{40}$/.test(hex)) {
        throw new Error(
            `address must be a 20-byte EVM address (40 hex chars after 0x), got: ${address}`,
        );
    }

    if (!allowZero && hex === "0".repeat(40)) {
        throw new Error(`address must not be the zero address`);
    }

    return hex;
}

function isNativeTokenSentinel(address) {
    return (
        typeof address === "string" &&
        address.toLowerCase() === NATIVE_TOKEN_SENTINEL
    );
}

function encodeChainId(chainId) {
    const value = assertU32(chainId);

    let bytes;
    if (value <= 0xff) {
        bytes = 1;
    } else if (value <= 0xffff) {
        bytes = 2;
    } else if (value <= 0xffffff) {
        bytes = 3;
    } else if (value <= 0xffffffff) {
        bytes = 4;
    } else {
        throw new Error("invalid chain id");
    }

    const chainIdHex = value.toString(16).padStart(bytes * 2, "0");
    const lenHex = bytes.toString(16).padStart(2, "0");

    // length-prefixed big-endian u32 encoding
    return `${lenHex}${chainIdHex}`;
}

function encodeEvmAddressPayload(address, { allowZeroAddress = false } = {}) {
    const addressHex = assertEvmAddress(address, allowZeroAddress);
    // 0x14 = 20 bytes
    return `14${addressHex}`;
}

function encodeSubstrateAddressPayload(coldkey) {
    const coldkeyHex = assertBytes32(coldkey, "substrate address").slice(2);
    // 0x20 = 32 bytes (Substrate AccountId)
    return `20${coldkeyHex}`;
}

// The quote API expects user/token identifiers in ERC-7930 interoperable form:
// version | chain_type | length-prefixed chain id | length-prefixed address payload.
// Keeping the chain id variable-width matters because the encoded bytes are part of the
// identifier itself, so extra leading zero bytes would produce a different resource id.
function encodeInteroperableAddress(chainId, addressPayload, chainType) {
    return `0x${ERC7930_VERSION}${chainType}${encodeChainId(chainId)}${addressPayload}`;
}

function encodePrefixed(chainId, address, options = {}) {
    const chainType = options.chainType ?? CHAIN_TYPE_EVM;
    const addressPayload =
        chainType === CHAIN_TYPE_SUBSTRATE
            ? encodeSubstrateAddressPayload(address)
            : encodeEvmAddressPayload(address, options);
    return encodeInteroperableAddress(chainId, addressPayload, chainType);
}

export function encodeUser(chainId, address, options = {}) {
    return encodePrefixed(chainId, address, options);
}

export function encodeSubstrateUser(chainId, coldkey) {
    return encodePrefixed(chainId, coldkey, { chainType: CHAIN_TYPE_SUBSTRATE });
}

export function encodeToken(chainId, address, options = {}) {
    return encodePrefixed(chainId, address, options);
}

function assertBytes32(value, name) {
    const hex = value.startsWith("0x") ? value.slice(2) : value;

    if (!/^[0-9a-fA-F]{64}$/.test(hex)) {
        throw new Error(`${name} must be a 32-byte hex value, got: ${value}`);
    }

    return `0x${hex.toLowerCase()}`;
}

/** ERC-7930 subnet Alpha asset ID: version | 0x8080 chain type | chain ref | netuid | hotkey. */
export function encodeSubnetAsset(chainId, netuid, delegatorHotkey) {
    assertU32(chainId);

    if (!Number.isInteger(netuid) || netuid < 0 || netuid > 0xffff) {
        throw new Error(`netuid must be a uint16, got: ${netuid}`);
    }

    const hotkey = assertBytes32(delegatorHotkey, "delegatorHotkey");
    const netuidHex = netuid.toString(16).padStart(4, "0");
    const hotkeyHex = hotkey.slice(2);
    const addressPayload = `22${netuidHex}${hotkeyHex}`;

    return encodeInteroperableAddress(chainId, addressPayload, CHAIN_TYPE_SUBSTRATE);
}

function resolveInputAsset(originChainId, inputAssetAddress) {
    if (typeof inputAssetAddress === "string" && inputAssetAddress.toLowerCase().startsWith("0x00018080")) {
        return inputAssetAddress;
    }

    return encodeToken(
        originChainId,
        assertConfiguredAddress(inputAssetAddress, "origin input asset"),
    );
}

function resolveOutputAsset(destinationChainId, outputAssetAddress) {
    if (typeof outputAssetAddress === "string" && outputAssetAddress.toLowerCase().startsWith("0x00018080")) {
        return outputAssetAddress;
    }

    if (isNativeTokenSentinel(outputAssetAddress)) {
        // Executable settlement still uses the EIP-7683 native sentinel on the destination chain.
        // Substrate payout is indicated by a substrate-encoded receiver plus subtensorData in the quote.
        return encodeToken(destinationChainId, outputAssetAddress);
    }

    return encodeToken(
        destinationChainId,
        assertConfiguredAddress(outputAssetAddress, "destination output asset"),
    );
}

function resolveReceiver(destinationChainId, args, destinationConfig) {
    if (args.destinationReceiverColdkey) {
        return encodeSubstrateUser(destinationChainId, args.destinationReceiverColdkey);
    }

    return encodeUser(
        destinationChainId,
        assertConfiguredAddress(
            args.destinationReceiverAddress ?? destinationConfig.defaultAdmin,
            "destination receiver",
        ),
    );
}

function resolveMinValidUntil(explicit) {
    const now = Math.floor(Date.now() / 1000);
    const minValidUntil = explicit ?? now + MAX_INTENT_VALIDITY_SECONDS;
    if (minValidUntil <= now) {
        throw new Error("minValidUntil must be in the future");
    }
    if (minValidUntil > now + MAX_INTENT_VALIDITY_SECONDS) {
        throw new Error(
            `minValidUntil must be at most ${MAX_INTENT_VALIDITY_SECONDS} seconds (5 minutes) from now`,
        );
    }
    return minValidUntil;
}

function assertPositiveIntegerString(value, name) {
    if (typeof value !== "string" || !/^[0-9]+$/.test(value)) {
        throw new Error(`${name} must be a non-negative integer string, got: ${value}`);
    }

    return value;
}

function assertConfiguredAddress(address, name) {
    if (typeof address !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(address)) {
        throw new Error(`${name} must be a valid EVM address, got: ${address}`);
    }

    if (address.toLowerCase() === ZERO_ADDRESS) {
        throw new Error(`${name} must not be the zero address`);
    }

    return address;
}

async function loadChainsConfig() {
    return JSON.parse(await readFile(CHAINS_CONFIG_PATH, "utf8"));
}

function getChainConfig(chainsConfig, chainId) {
    const config = chainsConfig[String(chainId)];

    if (!config) {
        throw new Error(`Missing chain config for chainId ${chainId} in ${CHAINS_CONFIG_PATH}`);
    }

    return config;
}

const LOCK = { kind: "the-compact" };
const FAILURE_HANDLING = ["refund-automatic"];
const SUPPORTED_TYPES = ["oif-resource-lock-v0"];

async function postQuote(request, baseUrl) {
    const quoteEndpoint = resolveQuoteEndpoint(baseUrl);

    try {
        return await fetch(quoteEndpoint, {
            method: "POST",
            headers: {
                "Content-Type": "application/json",
            },
            body: JSON.stringify(request),
        });
    } catch (error) {
        throw new Error(
            `Failed to reach quote API endpoint ${quoteEndpoint}: ${describeFetchFailure(error)}. ` +
                "Check that the URL is correct and that the quote API is running.",
        );
    }
}

export async function buildOpenIntentExactInputQuoteRequest(args) {
    const chainsConfig = await loadChainsConfig();
    const originConfig = getChainConfig(chainsConfig, args.originChainId);
    const destinationConfig = getChainConfig(chainsConfig, args.destinationChainId);

    // Keep users/receivers defaulted from chains.json, but require asset addresses explicitly.
    // The caller needs to declare which origin/destination tokens are being quoted rather than
    // implicitly inheriting the repo's current USDC config.
    const originUserAddress = assertConfiguredAddress(
        args.originUserAddress ?? originConfig.defaultAdmin,
        "origin user",
    );
    const inputAmount = assertPositiveIntegerString(args.inputAmount, "inputAmount");

    if (args.originChainId === args.destinationChainId) {
        throw new Error("originChainId and destinationChainId must differ");
    }

    return exactInputRequest({
        // The top-level request user and the input owner are intentionally the same for the
        // open-intent flow used in this repo: the signer that opens the intent also supplies
        // the origin-side funds.
        user: encodeUser(args.originChainId, originUserAddress),
        inputUser: encodeUser(args.originChainId, originUserAddress),
        inputAsset: resolveInputAsset(args.originChainId, args.inputAssetAddress),
        inputAmount,
        receiver: resolveReceiver(args.destinationChainId, args, destinationConfig),
        outputAsset: resolveOutputAsset(args.destinationChainId, args.outputAssetAddress),
        minValidUntil: resolveMinValidUntil(args.minValidUntil),
    });
}

function getQuotePreview(quoteResponse) {
    const quote = quoteResponse?.quotes?.[0];
    if (!quote) {
        throw new Error("Quote response is missing quotes[0]");
    }
    if (quote.preview) {
        return quote.preview;
    }
    const mandate = quote.order?.payload?.message?.mandate;
    if (mandate) {
        return mandate;
    }
    throw new Error("Quote response is missing quotes[0].preview and mandate");
}

export function extractQuotedOutputAmount(quoteResponse) {
    const preview = getQuotePreview(quoteResponse);
    const orderAmount =
        quoteResponse?.quotes?.[0]?.order?.payload?.message?.mandate?.outputs?.[0]?.amount;
    const previewAmount = preview.outputs?.[0]?.amount;
    const outputAmount = orderAmount ?? previewAmount;

    if (outputAmount == null) {
        throw new Error("Quote response is missing quotes[0] output amount");
    }

    return assertPositiveIntegerString(String(outputAmount), "quoted outputAmount");
}

export function extractSubstrateData(quoteResponse, side) {
    const preview = getQuotePreview(quoteResponse);
    const item = side === "input" ? preview.inputs?.[0] : preview.outputs?.[0];
    if (!item) {
        throw new Error(`Quote preview is missing ${side}s[0]`);
    }
    const subtensorData = item.subtensorData;
    if (!subtensorData || subtensorData === "0x" || subtensorData.length <= 2) {
        console.log(quoteResponse);
        throw new Error(`Quote preview is missing ${side}s[0].subtensorData`);
    }
    return subtensorData;
}

export function decodeSubstrateData(encoded) {
    const decoded = ethers.AbiCoder.defaultAbiCoder().decode(
        ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
        encoded,
    )[0];
    return {
        operationType: Number(decoded[0]),
        netuid: Number(decoded[1]),
        delegatorHotkey: decoded[2],
        recipientColdkey: decoded[3],
        amount: decoded[4].toString(),
    };
}

/**
 * Reads origin swap + destination output from the quote preview (TAO/wTAO -> USDC cross-chain).
 * @returns {{ swapInputAmount: string, amount: string, outputAmount: string, poolFee: string }}
 */
export function extractQuotedOpenIntentAmounts(quoteResponse) {
    const preview = getQuotePreview(quoteResponse);
    const input = preview.inputs?.[0];
    if (!input) {
        throw new Error("Quote preview is missing inputs[0]");
    }

    const swap = input.swap_on_input;
    if (!swap) {
        throw new Error(
            "Quote preview is missing inputs[0].swap_on_input (expected origin wTAO/wETH swap)",
        );
    }

    const output = preview.outputs?.[0];
    if (!output) {
        throw new Error("Quote preview is missing outputs[0]");
    }

    return {
        swapInputAmount: assertPositiveIntegerString(
            String(swap.input_amount_to_swap_from ?? input.amount),
            "swapInputAmount",
        ),
        amount: assertPositiveIntegerString(String(swap.input_amount), "originUsdcAmount"),
        outputAmount: assertPositiveIntegerString(String(output.amount), "outputAmount"),
        poolFee: assertPositiveIntegerString(String(swap.pool_fee), "poolFee"),
    };
}

export async function quoteOpenIntentOutputAmount(args, baseUrl) {
    const request = await buildOpenIntentExactInputQuoteRequest(args);
    const response = await postQuote(request, baseUrl);
    const responseText = await response.text();

    if (!response.ok) {
        throw new Error(
            `Quote request failed with ${response.status} ${response.statusText}: ${responseText}`,
        );
    }

    let quoteResponse;
    try {
        quoteResponse = JSON.parse(responseText);
    } catch {
        throw new Error(`Quote response is not valid JSON: ${responseText}`);
    }


    const openIntentAmounts = (() => {
        try {
            return extractQuotedOpenIntentAmounts(quoteResponse);
        } catch {
            return null;
        }
    })();

    return {
        request,
        quoteResponse,
        outputAmount: extractQuotedOutputAmount(quoteResponse),
        openIntentAmounts,
    };
}

function exactInputRequest(args) {
    return {
        user: args.user,
        intent: {
            intentType: "oif-swap",
            inputs: [
                {
                    user: args.inputUser,
                    asset: args.inputAsset,
                    amount: args.inputAmount,
                    lock: LOCK,
                },
            ],
            outputs: [
                {
                    receiver: args.receiver,
                    asset: args.outputAsset,
                },
            ],
            swapType: "exact-input",
            minValidUntil: args.minValidUntil,
            preference: "speed",
            failureHandling: FAILURE_HANDLING,
            partialFill: false,
        },
        supportedTypes: SUPPORTED_TYPES,
    };
}

function parseCliArgs(argv) {
    const options = {};

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        if (!arg.startsWith("--")) {
            throw new Error(`Unexpected argument: ${arg}`);
        }

        const key = arg.slice(2);
        const value = argv[i + 1];
        if (value == null || value.startsWith("--")) {
            throw new Error(`Missing value for --${key}`);
        }

        options[key] = value;
        i += 1;
    }

    return options;
}

function parseRequiredInteger(options, key) {
    const rawValue = options[key];
    if (rawValue == null) {
        throw new Error(`Missing required option --${key}`);
    }

    const value = Number(rawValue);
    if (!Number.isInteger(value)) {
        throw new Error(`--${key} must be an integer, got: ${rawValue}`);
    }

    return value;
}

function parseRequiredString(options, key) {
    const value = options[key];
    if (value == null || value.length === 0) {
        throw new Error(`Missing required option --${key}`);
    }

    return value;
}

function printUsage() {
    console.log(`Usage:
  node quoter-api.js output-amount --origin-chain-id <id> --destination-chain-id <id> --amount <integer>
  node quoter-api.js stake-output-amount --origin-chain-id <id> --destination-chain-id <id> --amount <integer> ...
  node quoter-api.js help

Options for output-amount:
  --origin-chain-id <id>
  --destination-chain-id <id>
  --amount <integer>
  --base-url <url>
  --input-asset-address <0x...>
  --output-asset-address <0x...>
  --origin-user-address <0x...>
  --destination-receiver-address <0x...>
  --min-valid-until <unix-seconds>

Options for stake-output-amount (in addition to shared quote options above):
  --netuid <integer>
  --delegator-hotkey <0x...>
  --recipient-coldkey <0x...>

Environment:
  QUOTER_API_BASE_URL_TESTNET / QUOTER_API_BASE_URL_MAINNET (selected via INTENT_ENV).
  QUOTER_API_BASE_URL is set at runtime after resolution by open-intent / test helpers.
  BASE_URL is also accepted for local development.`);
}

async function runCli(argv) {
    const [command, ...rest] = argv;

    if (command == null || command === "help" || command === "--help" || command === "-h") {
        printUsage();
        return;
    }

    if (command === "output-amount") {
        const options = parseCliArgs(rest);
        const result = await quoteOpenIntentOutputAmount(
            {
                originChainId: parseRequiredInteger(options, "origin-chain-id"),
                destinationChainId: parseRequiredInteger(options, "destination-chain-id"),
                inputAmount: parseRequiredString(options, "amount"),
                originUserAddress: options["origin-user-address"],
                destinationReceiverAddress: options["destination-receiver-address"],
                destinationReceiverColdkey: options["recipient-coldkey"],
                inputAssetAddress: parseRequiredString(options, "input-asset-address"),
                outputAssetAddress: parseRequiredString(options, "output-asset-address"),
                minValidUntil:
                    options["min-valid-until"] == null
                        ? undefined
                        : parseRequiredInteger(options, "min-valid-until"),
            },
            resolveBaseUrl(options["base-url"]),
        );

        process.stdout.write(`${result.outputAmount}\n`);
        return;
    }

    if (command === "stake-output-amount") {
        const options = parseCliArgs(rest);
        const originChainId = parseRequiredInteger(options, "origin-chain-id");
        const destinationChainId = parseRequiredInteger(options, "destination-chain-id");
        const netuid = parseRequiredInteger(options, "netuid");
        const delegatorHotkey = parseRequiredString(options, "delegator-hotkey");
        const recipientColdkey = parseRequiredString(options, "recipient-coldkey");
        const subnetOutputAsset = encodeSubnetAsset(destinationChainId, netuid, delegatorHotkey);

        const result = await quoteOpenIntentOutputAmount(
            {
                originChainId,
                destinationChainId,
                inputAmount: parseRequiredString(options, "amount"),
                originUserAddress: options["origin-user-address"],
                destinationReceiverAddress: options["destination-receiver-address"],
                destinationReceiverColdkey: recipientColdkey,
                inputAssetAddress: parseRequiredString(options, "input-asset-address"),
                outputAssetAddress: subnetOutputAsset,
                minValidUntil:
                    options["min-valid-until"] == null
                        ? undefined
                        : parseRequiredInteger(options, "min-valid-until"),
            },
            resolveBaseUrl(options["base-url"]),
        );

        const alphaHex = extractSubstrateData(result.quoteResponse, "output");
        const decoded = decodeSubstrateData(alphaHex);

        const payload = {
            outputAmount: result.outputAmount,
            subtensorData: alphaHex,
            netuid,
            delegatorHotkey: assertBytes32(delegatorHotkey, "delegatorHotkey"),
            recipientColdkey: decoded.recipientColdkey,
            amount: decoded.amount,
        };
        process.stdout.write(`${JSON.stringify(payload)}\n`);
        return;
    }

    throw new Error(`Unknown command: ${command}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
    try {
        await runCli(process.argv.slice(2));
    } catch (error) {
        console.error(error instanceof Error ? error.message : error);
        process.exitCode = 1;
    }
}
