// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {Snapshots} from "./Snapshots.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IFuzzSettlerViews} from "./Base.sol";
import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {PropertiesAsserts} from "./utils/PropertiesAsserts.sol";
import {ISpLedger} from "./SpecificViews.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";

/// @notice Contains the functions that check the properties (invariants)
abstract contract Properties is PropertiesAsserts, Snapshots {
    // ―――――――――――――――――――― Global properties ―――――――――――――――――――――
    // These properties must always hold after any function call.
    // They MUST BE PUBLIC so that fuzzers can find and call them.

    // Helpers (global section). Settler order: oft, settlementChain V2, tao.
    function _v2Settlers() internal view returns (FullSettlerV2[3] memory out) {
        out[0] = FullSettlerV2(payable(address(oftFullSettlerV2)));
        out[1] = FullSettlerV2(payable(address(settlementChainFullSettlerV2)));
        out[2] = FullSettlerV2(payable(address(taoFullSettlerV2)));
    }

    /// @notice GL-01: V2 settler USDC custody covers every ledger that is backed by USDC
    function property_settlerUsdcSolvency() public {
        FullSettlerV2[3] memory settlers = _v2Settlers();
        for (uint256 i; i < 3; i++) {
            FullSettlerV2 s = settlers[i];
            uint256 owed = s.balanceEscrowed() + s.balanceInFees() + s.balanceSameChain(address(usdc))
                + s.pendingSameChainFees(address(usdc)) + s.balanceSameChainFees(address(usdc));
            gte(usdc.balanceOf(address(s)), owed, "GL-01: settler USDC balance < tracked USDC ledgers");
        }
    }

    /// @notice GL-02: oft / settlementChain settlers hold at least their same-chain bucket totals per token
    function property_settlerSameChainTokenSolvency() public {
        FullSettlerV2[2] memory settlers = [
            FullSettlerV2(payable(address(oftFullSettlerV2))),
            FullSettlerV2(payable(address(settlementChainFullSettlerV2)))
        ];
        address[3] memory tokens = [address(wstTao), address(alphaVault), address(alphaVaultB)];
        for (uint256 i; i < 2; i++) {
            for (uint256 j; j < 3; j++) {
                address t = tokens[j];
                uint256 owed = settlers[i].balanceSameChain(t) + settlers[i].pendingSameChainFees(t)
                    + settlers[i].balanceSameChainFees(t);
                gte(
                    IERC20(t).balanceOf(address(settlers[i])), owed, "GL-02: settler token balance < same-chain buckets"
                );
            }
        }
    }

    /// @notice GL-03: root settler USDC covers payment, fees, current bond and treasury
    function property_rootUsdcSolvency() public {
        uint256 accounted = rootSettler.totalAvailablePayment() + rootSettler.totalAvailableFees()
            + rootSettler.currentBondAmount() + rootSettler.treasuryAmount();
        gte(usdc.balanceOf(address(rootSettler)), accounted, "GL-03: root USDC balance < accounted ledgers");
    }

    /// @notice GL-09: tracked order status moves only None -> Deposited -> Refunded; Refunded is terminal and clean
    function property_orderStatusTransitions() public {
        FullSettlerV2[3] memory settlers = _v2Settlers();
        for (uint256 i; i < 3; i++) {
            address a = address(settlers[i]);
            if (hasTrackedV2[a]) _checkOrderStatus(settlers[i], keccak256(abi.encode(trackedV2[a])), false);
            if (hasTrackedSameChain[a]) {
                _checkOrderStatus(settlers[i], keccak256(abi.encode(trackedSameChain[a])), true);
            }
        }
    }

    function _checkOrderStatus(
        FullSettlerV2 s,
        bytes32 id,
        bool sameChain
    ) internal {
        uint8 st = uint8(s.orderStatus(id));
        uint8 prev = ghosts.orderStatusSeen[id];
        lte(st, 3, "GL-09: invalid status");
        t(st != 2, "GL-09: order reached Claimed in V2");
        if (prev == 3) eq(st, 3, "GL-09: Refunded order changed status");
        if (prev == 1) t(st == 1 || st == 3, "GL-09: Deposited order moved to an illegal status");
        // prev == 0 means "not yet observed" (the ghost default), not "observed None": an open and its
        // refund can both land between two property calls, so None -> Refunded is not checkable here.
        if (st == 3) {
            t(s.fillRecords(id) == bytes32(0), "GL-09: Refunded order has a fill record");
            eq(s.orderFee(id), 0, "GL-09: Refunded order retains orderFee");
        }
        if (sameChain && s.fillRecords(id) != bytes32(0)) {
            eq(st, 1, "GL-09: filled same-chain order is not Deposited");
        }
        ghosts.orderStatusSeen[id] = st;
    }

    /// @notice GL-10: fillRecords is write-once for tracked orders
    function property_fillRecordsWriteOnce() public {
        FullSettlerV2[3] memory settlers = _v2Settlers();
        for (uint256 i; i < 3; i++) {
            address a = address(settlers[i]);
            if (hasTrackedV2[a]) _checkFillRecord(settlers[i], keccak256(abi.encode(trackedV2[a])));
            if (hasTrackedSameChain[a]) _checkFillRecord(settlers[i], keccak256(abi.encode(trackedSameChain[a])));
        }
    }

    function _checkFillRecord(
        FullSettlerV2 s,
        bytes32 id
    ) internal {
        bytes32 cur = s.fillRecords(id);
        bytes32 prev = ghosts.fillRecordSeen[id];
        if (prev != bytes32(0)) t(cur == prev, "GL-10: fillRecords changed after first write");
        ghosts.fillRecordSeen[id] = cur;
    }

    /// @notice GL-12: orderNonce and userNonce never decrease on any V2 settler
    /// @dev TODO: the `orderNonce + sum(userNonce) == open + openFor count` half needs wrapper counters.
    function property_noncesMonotonic() public {
        FullSettlerV2[3] memory settlers = _v2Settlers();
        for (uint256 i; i < 3; i++) {
            address a = address(settlers[i]);
            uint256 on = settlers[i].orderNonce();
            gte(on, ghosts.prevOrderNonce[a], "GL-12: orderNonce decreased");
            ghosts.prevOrderNonce[a] = on;
            for (uint256 j; j < actors.length; j++) {
                uint256 un = settlers[i].userNonce(actors[j]);
                gte(un, ghosts.prevUserNonce[a][actors[j]], "GL-12: userNonce decreased");
                ghosts.prevUserNonce[a][actors[j]] = un;
            }
        }
    }

    /// @notice GL-13: stake parked on i_feeHotkey equals the AlphaForGamma fees parked less claimed
    function property_parkedAlphaFee() public {
        bytes32 feeHotkey = taoAlphaSwapV2.i_feeHotkey();
        for (uint32 n = 1; n <= 2; n++) {
            uint256 stake = IStakingPrecompile(ISTAKING_ADDRESS).getStake(feeHotkey, MAPPED_COLDKEY, n);
            eq(
                stake,
                ghosts.alphaFeeParked[n] - ghosts.alphaFeeClaimed[n],
                "GL-13: fee-hotkey stake != parked - claimed"
            );
            ghosts.prevFeeStake[n] = stake;
        }
    }

    /// @notice GL-16: dispute status moves only NOT_DISPUTED -> IN_DISPUTE -> terminal; dispute bundle and bond are consistent
    function property_disputeStateValid() public {
        uint256 id = rootSettler.bundleId();
        (,, address proposer, uint32 challengeEnd, IRootSettler.Dispute status) = rootSettler.rootBundleProposals(id);
        uint8 st = uint8(status);
        uint8 prev = ghosts.bundleStatusSeen[id];
        if (prev >= 2) eq(st, prev, "GL-16: terminal dispute status changed");
        if (prev == 1) t(st >= 1, "GL-16: IN_DISPUTE moved back to NOT_DISPUTED");
        if (id > 0) {
            // the previous bundle's status must be frozen once a newer bundle exists
            // Only statuses actually observed are frozen: the older bundle may have been disputed and
            // resolved while it was still current, between two property calls.
            uint8 pst = uint8(_bundleStatus(id - 1));
            uint8 pprev = ghosts.bundleStatusSeen[id - 1];
            if (pprev >= 2) eq(pst, pprev, "GL-16: older terminal bundle status changed");
            else if (pprev == 1) t(pst >= 1, "GL-16: older IN_DISPUTE bundle moved back to NOT_DISPUTED");
            ghosts.bundleStatusSeen[id - 1] = pst;
        }
        (,, address disputer,,) = rootSettler.disputeRootBundle();
        t(
            (disputer != address(0)) == (id > 0 && status == IRootSettler.Dispute.IN_DISPUTE),
            "GL-16: disputeRootBundle set iff IN_DISPUTE"
        );
        if (st == uint8(IRootSettler.Dispute.DISPUTE_WON) || st == uint8(IRootSettler.Dispute.BOTH_WRONG)) {
            eq(uint256(challengeEnd), 0, "GL-16: resolved bundle keeps a challenge window");
        }
        if (rootSettler.currentBondAmount() != 0) {
            t(id > 0 && proposer != address(0), "GL-16: bond held without a bundle/proposer");
        }
        ghosts.bundleStatusSeen[id] = st;
    }

    function _bundleStatus(
        uint256 id
    ) internal view returns (IRootSettler.Dispute status) {
        (,,,, status) = rootSettler.rootBundleProposals(id);
    }

    /// @notice GL-17: bundleId never decreases and proposed bundles keep a proposer and repayment root
    /// @dev TODO: "+1 per successful propose" and claims/accountedTransfers flip checks need handler-side key lists.
    function property_bundleIdMonotonic() public {
        uint256 id = rootSettler.bundleId();
        gte(id, ghosts.prevBundleId, "GL-17: bundleId decreased");
        ghosts.prevBundleId = id;
        if (id > 0) {
            (bytes32 root,, address proposer,,) = rootSettler.rootBundleProposals(id);
            t(root != bytes32(0) && proposer != address(0), "GL-17: proposed bundle lost proposer or root");
        }
    }

    /// @notice GL-20: admin-set parameters stay inside their valid ranges
    function property_configInRange() public {
        t(taoAlphaSwapV2.feeBps() < 10_000, "GL-20: taoAlphaSwapV2 feeBps >= 10000");
        t(taoAlphaSwapV2.delegatorHotkey() != bytes32(0), "GL-20: delegatorHotkey is zero");
        address[3] memory ss =
            [address(oftFullSettlerV2), address(settlementChainFullSettlerV2), address(taoFullSettlerV2)];
        for (uint256 i; i < 3; i++) {
            lte(uint256(IFuzzSettlerViews(ss[i]).protocolFeeBps()), 10_000, "GL-20: protocolFeeBps > 10000");
        }
        gte(rootSettler.bondAmount(), rootSettler.MIN_BOND_AMOUNT(), "GL-20: bond below min");
        lte(rootSettler.bondAmount(), rootSettler.MAX_BOND_AMOUNT(), "GL-20: bond above max");
        gte(uint256(rootSettler.liveness()), uint256(rootSettler.MIN_LIVENESS()), "GL-20: liveness below min");
        lte(uint256(rootSettler.liveness()), uint256(rootSettler.MAX_LIVENESS()), "GL-20: liveness above max");
        t(rootSettler.getSupportedChains().length > 0, "GL-20: no supported chains");
    }

    /// @notice GL-21: taoFullSettlerV2 native balance never decreases (no native withdrawal path)
    /// @dev TODO: taoAlphaSwapV2 existential-deposit half skipped (claimFee interplay).
    function property_taoSettlerNativeNeverDrops() public {
        uint256 bal = address(taoFullSettlerV2).balance;
        gte(bal, ghosts.maxTaoSettlerNative, "GL-21: taoFullSettlerV2 native balance decreased");
        if (bal > ghosts.maxTaoSettlerNative) ghosts.maxTaoSettlerNative = bal;
    }

    // ――――――――――――――――――― Specific properties ――――――――――――――――――――
    // These properties must hold after specific function calls.
    // They MUST BE INTERNAL and called at the end of the relevant handlers.

    // ―――― SP helpers: snapshots taken as memory structs by the handlers (independent of Snapshots.sol) ――――

    /// @dev Ledger + balance snapshot of one V2 settler. Index 0 = usdc, 1 = wstTao.
    struct SpSnap {
        uint256 escrow;
        uint256 fees;
        uint256[2] same;
        uint256[2] pend;
        uint256[2] wd;
        uint256 wdTok;
        uint256 settlerTok;
        uint256 holderTok;
        uint256 settlerUsdc;
        uint256 settlerNative;
        uint256 settlerWeth;
        uint256 holderNative;
        uint256 orderNonce;
        uint256 userNonce;
        uint256[3] actorUsdc;
        uint256[3] actorWst;
    }

    /// @dev Root settler snapshot.
    struct SpRoot {
        uint256 usdc;
        uint256 payment;
        uint256 fees;
        uint256 bond;
        uint256 treasury;
        uint256 bundleId;
        bytes32 root;
        address proposer;
        uint32 challengeEnd;
        IRootSettler.Dispute status;
    }

    /// @dev TaoAlphaSwapV2 snapshot: balances of native, weth, usdc, outputToken, wstTao, alphaVault, alphaVaultB.
    struct SpSwap {
        uint256[7] bal;
        uint256[2] feeStake;
        uint256 feeBps;
        uint256 nonce;
    }

    function _spBal(
        address token,
        address who
    ) internal view returns (uint256) {
        if (token == address(0) || token.code.length == 0) return 0;
        try IERC20(token).balanceOf(who) returns (uint256 v) {
            return v;
        } catch {
            return 0;
        }
    }

    function _spSnap(
        address settler,
        address token,
        address holder,
        address user
    ) internal view returns (SpSnap memory s) {
        ISpLedger l = ISpLedger(settler);
        s.escrow = IFuzzSettlerViews(settler).balanceEscrowed();
        s.fees = IFuzzSettlerViews(settler).balanceInFees();
        address[2] memory toks = [address(usdc), address(wstTao)];
        for (uint256 i; i < 2; i++) {
            s.same[i] = l.balanceSameChain(toks[i]);
            s.pend[i] = l.pendingSameChainFees(toks[i]);
            s.wd[i] = l.balanceSameChainFees(toks[i]);
        }
        s.wdTok = l.balanceSameChainFees(token);
        s.settlerTok = _spBal(token, settler);
        s.holderTok = _spBal(token, holder);
        s.settlerUsdc = usdc.balanceOf(settler);
        s.settlerNative = settler.balance;
        s.settlerWeth = weth.balanceOf(settler);
        s.holderNative = holder.balance;
        s.orderNonce = IFuzzSettlerViews(settler).orderNonce();
        s.userNonce = IFuzzSettlerViews(settler).userNonce(user);
        for (uint256 i; i < 3 && i < actors.length; i++) {
            s.actorUsdc[i] = usdc.balanceOf(actors[i]);
            s.actorWst[i] = wstTao.balanceOf(actors[i]);
        }
    }

    function _spRoot() internal view returns (SpRoot memory r) {
        r.usdc = usdc.balanceOf(address(rootSettler));
        r.payment = rootSettler.totalAvailablePayment();
        r.fees = rootSettler.totalAvailableFees();
        r.bond = rootSettler.currentBondAmount();
        r.treasury = rootSettler.treasuryAmount();
        r.bundleId = rootSettler.bundleId();
        (r.root,, r.proposer, r.challengeEnd, r.status) = rootSettler.rootBundleProposals(r.bundleId);
    }

    function _spSwap(
        address user
    ) internal view returns (SpSwap memory w) {
        address c = address(taoAlphaSwapV2);
        w.bal[0] = c.balance;
        w.bal[1] = weth.balanceOf(c);
        w.bal[2] = usdc.balanceOf(c);
        w.bal[3] = outputToken.balanceOf(c);
        w.bal[4] = wstTao.balanceOf(c);
        w.bal[5] = alphaVault.balanceOf(c);
        w.bal[6] = alphaVaultB.balanceOf(c);
        w.feeStake[0] =
            IStakingPrecompile(ISTAKING_ADDRESS).getStake(taoAlphaSwapV2.i_feeHotkey(), MAPPED_COLDKEY, ALPHA_NETUID);
        w.feeStake[1] =
            IStakingPrecompile(ISTAKING_ADDRESS).getStake(taoAlphaSwapV2.i_feeHotkey(), MAPPED_COLDKEY, ALPHA_NETUID_B);
        w.feeBps = taoAlphaSwapV2.feeBps();
        w.nonce = taoAlphaSwapV2.userNonce(user);
    }

    function _spIdx(
        address token
    ) internal view returns (uint256) {
        return token == address(wstTao) ? 1 : 0;
    }

    // ―――――――――――――――――――――― Open / openFor ――――――――――――――――――――――

    /// @notice SP-01: an open with zero user input (zero native on the native branch) must revert
    function property_zeroInputOpenReverts(
        bool succeeded
    ) internal {
        t(!succeeded, "SP-01: open with zero user input succeeded (free escrow)");
    }

    /// @notice SP-02: ledger credit of the input token is backed by the settler's balance increase, payer paid out
    function property_openCreditBackedByPayer(
        IFullSettlerV2.InputOrderData memory input,
        SpSnap memory b,
        SpSnap memory a,
        uint256 value
    ) internal {
        uint256 i = _spIdx(input.inputToken);
        uint256 ledgerB = b.same[i] + b.pend[i] + b.wd[i];
        uint256 ledgerA = a.same[i] + a.pend[i] + a.wd[i];
        if (i == 0) {
            ledgerB += b.escrow + b.fees;
            ledgerA += a.escrow + a.fees;
        }
        // (ledgerA - ledgerB) <= (settlerTokA - settlerTokB), written without subtraction
        lte(ledgerA + b.settlerTok, ledgerB + a.settlerTok, "SP-02: open credited more than the settler received");
        if (ledgerA > ledgerB) {
            if (input.inputTokenToSwapFrom == address(0)) {
                lt(a.holderTok, b.holderTok, "SP-02: credit without payer token outflow");
            } else if (input.inputTokenToSwapFrom == NATIVE_SENTINEL) {
                t(value != 0 && a.holderNative < b.holderNative, "SP-02: credit without payer native outflow");
            }
        }
    }

    /// @notice SP-03: exact fee split and bucket targeting of an open
    function property_openLedgerSplitExact(
        address settler,
        IFullSettlerV2.InputOrderData memory input,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        uint256 bps = IFuzzSettlerViews(settler).protocolFeeBps();
        bool sameChain = input.destinationChainId == block.chainid;
        uint256 i = _spIdx(input.inputToken);
        uint256 gross;
        uint256 fee;
        if (input.inputTokenToSwapFrom == address(0)) {
            gross = input.inputAmount;
            fee = (gross * bps) / 10_000;
            eq(b.holderTok, a.holderTok + gross, "SP-03: payer did not pay exactly gross");
            eq(a.settlerTok, b.settlerTok + gross, "SP-03: settler did not receive exactly gross");
        } else {
            // swap path: credited total is whatever the router returned; the fee is still the floor of it
            gross = (a.escrow - b.escrow) + (a.fees - b.fees) + (a.pend[i] - b.pend[i]) + (a.same[i] - b.same[i]);
            fee = (gross * bps) / 10_000;
        }
        uint256 net = gross - fee;
        if (!sameChain) {
            eq(a.escrow, b.escrow + net, "SP-03: cross-chain escrow credit != net");
            eq(a.fees, b.fees + fee, "SP-03: cross-chain fee credit != fee");
            for (uint256 k; k < 2; k++) {
                eq(a.same[k], b.same[k], "SP-03: cross-chain open touched same-chain escrow");
                eq(a.pend[k], b.pend[k], "SP-03: cross-chain open touched pending fees");
            }
        } else {
            eq(a.escrow, b.escrow, "SP-03: same-chain open touched cross-chain escrow");
            eq(a.fees, b.fees, "SP-03: same-chain open touched cross-chain fees");
            if (input.inputTokenToSwapFrom == address(0)) {
                eq(a.same[i], b.same[i] + net, "SP-03: same-chain escrow credit != net");
                eq(a.pend[i], b.pend[i] + fee, "SP-03: same-chain pending fee credit != fee");
            }
            eq(a.wd[0], b.wd[0], "SP-03: open changed withdrawable usdc fees");
            eq(a.wd[1], b.wd[1], "SP-03: open changed withdrawable wst fees");
        }
    }

    /// @notice SP-04: nonce movement of open (orderNonce + 1) and openFor (userNonce[user] + 1)
    /// @dev The "orderStatus was None / seen-set" half is enforced by the settler itself (InvalidOrderId) and not mirrored.
    function property_orderNonceAdvances(
        SpSnap memory b,
        SpSnap memory a,
        bool gasless
    ) internal {
        if (gasless) {
            eq(a.orderNonce, b.orderNonce, "SP-04: openFor moved orderNonce");
            eq(a.userNonce, b.userNonce + 1, "SP-04: openFor did not bump userNonce by exactly 1");
        } else {
            eq(a.orderNonce, b.orderNonce + 1, "SP-04: open did not bump orderNonce by exactly 1");
            eq(a.userNonce, b.userNonce, "SP-04: open moved userNonce");
        }
    }

    /// @notice SP-05: only order.user is debited; the relayer never loses; nobody else moves
    function property_openForPayerIsolation(
        address user,
        address relayer,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        for (uint256 i; i < 3 && i < actors.length; i++) {
            if (actors[i] == user) continue;
            if (actors[i] == relayer) {
                gte(a.actorUsdc[i], b.actorUsdc[i], "SP-05: relayer lost USDC");
                gte(a.actorWst[i], b.actorWst[i], "SP-05: relayer lost wst");
            } else {
                eq(a.actorUsdc[i], b.actorUsdc[i], "SP-05: bystander USDC changed");
                eq(a.actorWst[i], b.actorWst[i], "SP-05: bystander wst changed");
            }
        }
    }

    /// @notice SP-26: a native open wraps msg.value and leaves no native on the settler
    function property_nativeOpenLeavesNoNative(
        SpSnap memory b,
        SpSnap memory a,
        uint256 value
    ) internal {
        eq(a.settlerNative, b.settlerNative, "SP-26: native open left native on the settler");
        // The router mock consumes the wrapped amount, so only an upper bound is exact: no more than msg.value stays as WETH.
        lte(a.settlerWeth, b.settlerWeth + value, "SP-26: WETH held rose by more than msg.value");
    }

    /// @dev Snapshot before an open (payer = msg.sender = actor) or openFor (payer = order.user).
    function _spOpenBefore(
        address settler,
        bytes memory orderData,
        bool gasless
    ) internal view returns (SpSnap memory) {
        IFullSettlerV2.InputOrderData memory input = abi.decode(orderData, (IFullSettlerV2.InputOrderData));
        return _spSnap(settler, input.inputToken, gasless ? input.user : actor, input.user);
    }

    /// @dev Runs every open/openFor postcondition. `relayer` is msg.sender; the payer is order.user for openFor.
    function _spCheckOpen(
        address settler,
        bytes memory orderData,
        uint256 value,
        bool gasless,
        SpSnap memory b
    ) internal {
        IFullSettlerV2.InputOrderData memory input = abi.decode(orderData, (IFullSettlerV2.InputOrderData));
        address payer = gasless ? input.user : actor;
        SpSnap memory a = _spSnap(settler, input.inputToken, payer, input.user);
        property_openCreditBackedByPayer(input, b, a, value);
        property_openLedgerSplitExact(settler, input, b, a);
        property_orderNonceAdvances(b, a, gasless);
        property_openForPayerIsolation(payer, actor, b, a);
        if (input.inputTokenToSwapFrom == NATIVE_SENTINEL) property_nativeOpenLeavesNoNative(b, a, value);
    }

    // ―――――――――――――――――――――― Refund / fill ――――――――――――――――――――――

    /// @notice SP-06: refund pays exactly inputAmount + orderFee, flips status, deletes the fee, moves one bucket pair
    function property_refundExact(
        address settler,
        IFullSettlerV2.OrderData memory o,
        bytes32 id,
        uint256 feeBefore,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        uint256 amount = o.inputAmount + feeBefore;
        t(ISpLedger(settler).orderStatus(id) == 3, "SP-06: refunded order is not Refunded");
        eq(ISpLedger(settler).orderFee(id), 0, "SP-06: orderFee not deleted on refund");
        eq(a.settlerTok + amount, b.settlerTok, "SP-06: settler token outflow != inputAmount + fee");
        if (o.refundTo == o.user) {
            eq(a.holderTok, b.holderTok + amount, "SP-06: refundTo did not receive inputAmount + fee");
        }
        uint256 i = _spIdx(o.inputToken);
        if (o.destinationChainId != o.originChainId) {
            eq(a.escrow + o.inputAmount, b.escrow, "SP-06: escrow not reduced by inputAmount");
            eq(a.fees + feeBefore, b.fees, "SP-06: in-fees not reduced by fee");
            eq(a.same[i], b.same[i], "SP-06: cross-chain refund touched same-chain escrow");
            eq(a.pend[i], b.pend[i], "SP-06: cross-chain refund touched pending fees");
        } else {
            eq(a.same[i] + o.inputAmount, b.same[i], "SP-06: same-chain escrow not reduced by inputAmount");
            eq(a.pend[i] + feeBefore, b.pend[i], "SP-06: pending fees not reduced by fee");
            eq(a.escrow, b.escrow, "SP-06: same-chain refund touched cross-chain escrow");
            eq(a.fees, b.fees, "SP-06: same-chain refund touched cross-chain fees");
        }
    }

    /// @notice SP-12: same-chain fill moves fee pending -> withdrawable, pays exactly inputAmount to payTo
    function property_sameChainFillExact(
        address settler,
        IFullSettlerV2.OrderData memory o,
        bytes32 id,
        uint256 fee,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        uint256 i = _spIdx(o.inputToken);
        eq(a.pend[i] + fee, b.pend[i], "SP-12: pending fees not reduced by the order fee");
        eq(a.wd[i], b.wd[i] + fee, "SP-12: withdrawable fees not raised by the order fee");
        eq(a.same[i] + o.inputAmount, b.same[i], "SP-12: same-chain escrow not reduced by inputAmount");
        eq(a.escrow, b.escrow, "SP-12: same-chain fill touched cross-chain escrow");
        eq(a.fees, b.fees, "SP-12: same-chain fill touched cross-chain fees");
        eq(a.settlerTok + o.inputAmount, b.settlerTok, "SP-12: settler token outflow != inputAmount");
        eq(a.holderTok, b.holderTok + o.inputAmount, "SP-12: payTo did not receive exactly inputAmount");
        t(ISpLedger(settler).fillRecords(id) != bytes32(0), "SP-12: fill not recorded");
    }

    /// @notice SP-15: a destination-side fill of a cross-chain order leaves every bucket, status and fee untouched
    function property_crossChainFillLeavesOriginUntouched(
        address settler,
        bytes32 id,
        uint256 statusBefore,
        uint256 feeBefore,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        t(ISpLedger(settler).fillRecords(id) != bytes32(0), "SP-15: fill not recorded");
        eq(a.escrow, b.escrow, "SP-15: cross-chain fill changed escrow");
        eq(a.fees, b.fees, "SP-15: cross-chain fill changed in-fees");
        for (uint256 k; k < 2; k++) {
            eq(a.same[k], b.same[k], "SP-15: cross-chain fill changed same-chain escrow");
            eq(a.pend[k], b.pend[k], "SP-15: cross-chain fill changed pending fees");
            eq(a.wd[k], b.wd[k], "SP-15: cross-chain fill changed withdrawable fees");
        }
        eq(ISpLedger(settler).orderStatus(id), statusBefore, "SP-15: cross-chain fill changed orderStatus");
        eq(ISpLedger(settler).orderFee(id), feeBefore, "SP-15: cross-chain fill changed orderFee");
    }

    /// @notice SP-14 (partial): an order exits escrow once; a repeated fill / refund of the same order must revert
    function property_fillRefundExclusive(
        bool secondExitSucceeded
    ) internal {
        t(!secondExitSucceeded, "SP-14: order left escrow twice (repeat fill/refund succeeded)");
    }

    // ―――――――――――――――――――――― Send funds / fees ――――――――――――――――――――――

    /// @notice SP-11: a second identical settlementChain send (same bundle, timestamp, payment, fee) must revert
    function property_duplicateSendAtomic(
        bool duplicateSucceeded
    ) internal {
        t(!duplicateSucceeded, "SP-11: duplicate send credited the root twice");
    }

    /// @notice SP-09: sendFundsToSettlementChain lowers exactly the two ledgers and the settler USDC
    function property_sendFundsExact(
        uint256 payment,
        uint256 fee,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        eq(a.escrow + payment, b.escrow, "SP-09: escrow not lowered by exactly paymentAmount");
        eq(a.fees + fee, b.fees, "SP-09: in-fees not lowered by exactly feeAmount");
        for (uint256 k; k < 2; k++) {
            eq(a.same[k], b.same[k], "SP-09: send changed same-chain escrow");
            eq(a.pend[k], b.pend[k], "SP-09: send changed pending fees");
            eq(a.wd[k], b.wd[k], "SP-09: send changed withdrawable fees");
        }
        eq(a.settlerUsdc + payment + fee, b.settlerUsdc, "SP-09: settler USDC drop != payment + fee");
    }

    /// @notice SP-10: stargate mock receives exactly payment + fee and no allowance is left behind
    function property_stargateEgressAndAllowance(
        address settler,
        uint256 stargateBefore,
        uint256 total
    ) internal {
        eq(usdc.balanceOf(address(stargate)), stargateBefore + total, "SP-10: stargate did not receive payment + fee");
        eq(usdc.allowance(settler, address(stargate)), 0, "SP-10: dangling USDC allowance to stargate");
    }

    /// @notice SP-09 / SP-48 (settlement chain, local bridge): root is credited exactly like fundsReceived
    function property_localBridgeCreditsRoot(
        uint256 payment,
        uint256 fee,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        eq(a.usdc, b.usdc + payment + fee, "SP-09: root USDC did not rise by payment + fee");
        eq(a.payment, b.payment + payment, "SP-48: root totalAvailablePayment credit != payment");
        eq(a.fees, b.fees + fee, "SP-48: root totalAvailableFees credit != fee");
        eq(a.bond, b.bond, "SP-48: crediting changed the bond");
        eq(a.treasury, b.treasury, "SP-48: crediting changed the treasury");
    }

    /// @notice SP-18: withdrawSameChainFees lowers the fee bucket and the settler balance by exactly amount
    function property_withdrawSameChainFeesExact(
        uint256 amount,
        address to,
        address settler,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        eq(a.wdTok + amount, b.wdTok, "SP-18: withdrawable fees not lowered by exactly amount");
        eq(a.settlerTok + amount, b.settlerTok, "SP-18: settler token outflow != amount");
        if (to != settler) eq(a.holderTok, b.holderTok + amount, "SP-18: receiver did not get exactly amount");
        eq(a.escrow, b.escrow, "SP-18: fee withdrawal changed escrow");
        eq(a.fees, b.fees, "SP-18: fee withdrawal changed in-fees");
        for (uint256 k; k < 2; k++) {
            eq(a.same[k], b.same[k], "SP-18: fee withdrawal changed same-chain escrow");
            eq(a.pend[k], b.pend[k], "SP-18: fee withdrawal changed pending fees");
        }
    }

    /// @notice SP-27: a Subtensor fill consumes exactly outputAmount of solver native and leaves the settler level
    function property_subtensorFillNativeConserved(
        address settler,
        bytes32 orderId,
        uint256 outputAmount,
        uint256 solverNativeBefore,
        bool checkSettlerNative,
        SpSnap memory b,
        SpSnap memory a
    ) internal {
        // The solver's own native outflow is not asserted: how `msg.value` is funded differs between the Foundry
        // prank model and the fuzzers' sender model, so the balance delta of the pranked actor is not reliable.
        solverNativeBefore;
        // AlphaStake is skipped: the staking precompile mock does not burn the native it is paid with.
        if (checkSettlerNative) {
            gte(a.settlerNative, b.settlerNative, "SP-27: settler native decreased");
            lte(
                a.settlerNative,
                b.settlerNative + (outputAmount % RAO),
                "SP-27: settler native rose by more than sub-rao dust"
            );
        }
        eq(a.settlerWeth, b.settlerWeth, "SP-27: settler WETH changed");
        eq(a.escrow, b.escrow, "SP-27: subtensor fill changed escrow");
        eq(a.fees, b.fees, "SP-27: subtensor fill changed in-fees");
        // SP-28: the fill is recorded under exactly the supplied orderId
        t(ISpLedger(settler).fillRecords(orderId) != bytes32(0), "SP-28: fill not recorded under the supplied orderId");
    }

    // ―――――――――――――――――――――― TaoAlphaSwapV2 ――――――――――――――――――――――

    /// @notice SP-30: a swap never reduces a balance the contract already held (fees); SP-32: fee-hotkey stake moves
    ///         only by the AlphaForGamma parked fee
    function property_swapNeverSpendsHeldBalances(
        SpSwap memory b,
        SpSwap memory a
    ) internal {
        for (uint256 i; i < 7; i++) {
            gte(a.bal[i], b.bal[i], "SP-30: swap reduced a balance the contract already held");
        }
        gte(a.feeStake[0], b.feeStake[0], "SP-30: swap reduced the fee-hotkey stake (netuid 1)");
        gte(a.feeStake[1], b.feeStake[1], "SP-30: swap reduced the fee-hotkey stake (netuid 2)");
    }

    /// @notice SP-32: AlphaForGamma parks exactly floor(amountIn * feeBps / 10_000) alpha on i_feeHotkey; no other kind moves it
    function property_alphaForGammaParksFee(
        TaoAlphaSwapV2.SwapInstructions memory s,
        SpSwap memory b,
        SpSwap memory a
    ) internal {
        uint256 parked;
        if (s.kind == TaoAlphaSwapV2.SwapKind.AlphaForGamma) parked = (s.amountIn * b.feeBps) / 10_000;
        for (uint256 k; k < 2; k++) {
            uint32 netuid = k == 0 ? ALPHA_NETUID : ALPHA_NETUID_B;
            uint256 expected = (s.kind == TaoAlphaSwapV2.SwapKind.AlphaForGamma && s.netuid == netuid) ? parked : 0;
            eq(a.feeStake[k], b.feeStake[k] + expected, "SP-32: fee-hotkey stake moved by other than the parked fee");
        }
    }

    /// @notice SP-34: swapFor moves only the signer's nonce (by 1) and leaves the relayer's balances unchanged
    function property_swapForRelay(
        address relayer,
        uint256[3] memory relayerBefore,
        uint256 nonceBefore,
        uint256 nonceAfter
    ) internal {
        eq(nonceAfter, nonceBefore + 1, "SP-34: swapFor did not bump the signer nonce by exactly 1");
        eq(weth.balanceOf(relayer), relayerBefore[0], "SP-34: relayer WETH changed");
        eq(usdc.balanceOf(relayer), relayerBefore[1], "SP-34: relayer USDC changed");
        eq(relayer.balance, relayerBefore[2], "SP-34: relayer native changed");
    }

    /// @notice SP-34 (nonce half): swap() never moves a userNonce
    function property_swapLeavesNonces(
        uint256 before_,
        uint256 after_
    ) internal {
        eq(after_, before_, "SP-34: swap() moved userNonce");
    }

    /// @notice SP-41: claimFee moves exactly amount from the contract to the receiver
    function property_claimFeeExact(
        uint256 amount,
        address receiver,
        uint256 contractBefore,
        uint256 receiverBefore
    ) internal {
        eq(
            usdc.balanceOf(address(taoAlphaSwapV2)) + amount,
            contractBefore,
            "SP-41: claimFee contract outflow != amount"
        );
        if (receiver != address(taoAlphaSwapV2)) {
            eq(usdc.balanceOf(receiver), receiverBefore + amount, "SP-41: claimFee receiver inflow != amount");
        }
    }

    // ―――――――――――――――――――――― RootSettler ――――――――――――――――――――――

    /// @notice SP-44: proposeRootBundle creates bundle+1 for the caller, swaps the bond, touches nothing else
    function property_proposeRootBundleExact(
        address proposer,
        uint256 liveness,
        uint256 bondAmount,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        eq(a.bundleId, b.bundleId + 1, "SP-44: bundleId did not grow by exactly 1");
        t(a.proposer == proposer, "SP-44: proposer is not the caller");
        t(a.status == IRootSettler.Dispute.NOT_DISPUTED, "SP-44: new bundle not NOT_DISPUTED");
        eq(
            uint256(a.challengeEnd),
            uint256(uint32(block.timestamp + liveness)),
            "SP-44: challengeEnd != now + liveness"
        );
        eq(a.bond, bondAmount, "SP-44: currentBondAmount != bondAmount");
        uint256 refunded = (b.bond != 0 && b.proposer != address(0)) ? b.bond : 0;
        eq(a.usdc + refunded, b.usdc + bondAmount, "SP-44: root USDC delta != bondAmount - refundedBond");
        eq(a.payment, b.payment, "SP-44: proposal changed totalAvailablePayment");
        eq(a.fees, b.fees, "SP-44: proposal changed totalAvailableFees");
        eq(a.treasury, b.treasury, "SP-44: proposal changed treasury");
    }

    /// @notice SP-45: createDisputeRootBundle pulls exactly bondAmount and flips the current bundle to IN_DISPUTE
    function property_createDisputeExact(
        uint256 bondAmount,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        t(a.status == IRootSettler.Dispute.IN_DISPUTE, "SP-45: bundle not IN_DISPUTE after dispute");
        eq(a.bond, b.bond + bondAmount, "SP-45: currentBondAmount did not grow by exactly bondAmount");
        eq(a.usdc, b.usdc + bondAmount, "SP-45: root USDC did not grow by exactly bondAmount");
        eq(a.bundleId, b.bundleId, "SP-45: dispute changed bundleId");
        eq(a.treasury, b.treasury, "SP-45: dispute changed treasury");
        eq(a.payment, b.payment, "SP-45: dispute changed totalAvailablePayment");
        eq(a.fees, b.fees, "SP-45: dispute changed totalAvailableFees");
        (bytes32 disputedRoot,,,,) = rootSettler.disputeRootBundle();
        t(disputedRoot != bytes32(0) && disputedRoot != b.root, "SP-45: invalid stored dispute root");
    }

    /// @notice SP-46: resolveDispute classifies by root equality and applies the matching outcome
    function property_resolveDisputeExact(
        bytes32 chosen,
        bytes32 disputedRoot,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        eq(a.bundleId, b.bundleId, "SP-46: resolve changed bundleId");
        eq(a.payment, b.payment, "SP-46: resolve changed totalAvailablePayment");
        eq(a.fees, b.fees, "SP-46: resolve changed totalAvailableFees");
        eq(a.usdc, b.usdc, "SP-46: resolve moved root USDC");
        (bytes32 remaining,,,,) = rootSettler.disputeRootBundle();
        t(remaining == bytes32(0), "SP-46: disputeRootBundle not deleted");
        if (chosen == b.root) {
            t(a.status == IRootSettler.Dispute.DISPUTE_LOST, "SP-46: original root did not give DISPUTE_LOST");
            t(a.root == b.root && a.proposer == b.proposer, "SP-46: DISPUTE_LOST changed the proposal");
            eq(a.bond, b.bond, "SP-46: DISPUTE_LOST changed the bond");
            eq(a.treasury, b.treasury, "SP-46: DISPUTE_LOST changed the treasury");
        } else if (chosen == disputedRoot) {
            t(a.status == IRootSettler.Dispute.DISPUTE_WON, "SP-46: dispute root did not give DISPUTE_WON");
            t(a.root == disputedRoot, "SP-46: DISPUTE_WON did not install the dispute bundle");
            eq(uint256(a.challengeEnd), 0, "SP-46: DISPUTE_WON challengeEnd != 0");
            eq(a.bond, b.bond, "SP-46: DISPUTE_WON changed the bond");
            eq(a.treasury, b.treasury, "SP-46: DISPUTE_WON changed the treasury");
        } else {
            t(a.status == IRootSettler.Dispute.BOTH_WRONG, "SP-46: neither root did not give BOTH_WRONG");
            eq(a.bond, 0, "SP-46: BOTH_WRONG left a bond");
            eq(a.treasury, b.treasury + b.bond, "SP-46: BOTH_WRONG did not slash the bond to treasury");
            eq(uint256(a.challengeEnd), 0, "SP-46: BOTH_WRONG challengeEnd != 0");
        }
    }

    /// @notice SP-47: claim moves exactly `amount` out of totalAvailablePayment and the root's USDC to the recipient
    function property_claimExact(
        uint256 amount,
        address recipient,
        uint256 bundleId_,
        uint256 recipientBefore,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        eq(a.payment + amount, b.payment, "SP-47: totalAvailablePayment not lowered by exactly amount");
        eq(a.usdc + amount, b.usdc, "SP-47: root USDC outflow != amount");
        eq(usdc.balanceOf(recipient), recipientBefore + amount, "SP-47: recipient inflow != amount");
        t(rootSettler.claims(bundleId_, recipient), "SP-47: claim flag not set");
        eq(a.fees, b.fees, "SP-47: claim changed totalAvailableFees");
        eq(a.bond, b.bond, "SP-47: claim changed currentBondAmount");
        eq(a.treasury, b.treasury, "SP-47: claim changed treasury");
        eq(a.bundleId, b.bundleId, "SP-47: claim changed bundleId");
    }

    /// @notice SP-48: orphan funds credit payment by expectedPayment and fees by (actual - expectedPayment)
    function property_incomingFundsCreditedExactly(
        uint256 expectedPayment,
        uint256 actualReceived,
        SpRoot memory b,
        SpRoot memory a
    ) internal {
        eq(a.payment, b.payment + expectedPayment, "SP-48: payment credit != expectedPayment");
        eq(a.fees + expectedPayment, b.fees + actualReceived, "SP-48: fee credit != actual - expectedPayment");
        eq(a.usdc, b.usdc, "SP-48: orphan accounting moved root USDC");
        eq(a.bond, b.bond, "SP-48: crediting changed the bond");
        eq(a.treasury, b.treasury, "SP-48: crediting changed the treasury");
    }
}
