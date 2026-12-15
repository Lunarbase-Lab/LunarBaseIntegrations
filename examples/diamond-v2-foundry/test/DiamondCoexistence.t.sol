// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {AggregatorHarness, IDiamondTrading, IERC20Route, IV1Trading, IWrappedBNB} from "../src/AggregatorHarness.sol";

interface IDiamondFixture {
    struct Config {
        uint32 gEqPpm;
        uint32 gImbPpm;
        uint32 qMaxBps;
        uint32 sMaxBps;
        uint32 dMinBps;
        int32 dMaxBps;
    }

    struct ConfigUpdate {
        address asset;
        Config config;
        uint8 fields;
        uint256 pushDeadline;
    }

    struct Price {
        address asset;
        uint40 price;
    }
    function owner() external view returns (address);
    function OPERATOR_1() external view returns (address);
    function unpause() external;
    function setLanePaused(address asset, bool paused) external;
    // forge-lint: disable-next-line(mixed-case-function)
    function updateCurves_0x01b3aa9c(uint40 deadline, ConfigUpdate[] calldata curves, Price[] calldata prices) external;
    // forge-lint: disable-next-line(mixed-case-function)
    function update_0x102f01b9f(uint40 deadline, Price[] calldata prices) external;
    function sync(address asset) external;
    function setPartnerInfo(address router, address asset, uint24 share, uint24 markup, address operator) external;
}

interface IPermit2Domain {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

interface IDiamondPermit {
    struct Permissions {
        address token;
        uint256 amount;
    }

    struct Permit {
        Permissions permitted;
        uint256 nonce;
        uint256 deadline;
    }
    function swapExactIn(IDiamondTrading.ExactIn calldata order, Permit calldata permit, bytes calldata signature)
        external
        payable
        returns (uint256);
    function swapExactOut(IDiamondTrading.ExactOut calldata order, Permit calldata permit, bytes calldata signature)
        external
        payable
        returns (uint256);
}

contract DiamondCoexistenceTest is Test {
    address constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address constant BTCB = 0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c;
    address constant NVDAB = 0x02Fca66C1D1aFB4E2A7884261eB00F63598a7436;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address constant DIAMOND = 0x00008A130e1a6B9195c17818cACF5d9990AA1B99;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    bytes32 constant SWAP_TOPIC =
        keccak256("SwapExecuted(address,address,address,bool,uint256,uint256,int256,uint256,uint256,uint32)");
    IDiamondTrading constant POOL = IDiamondTrading(DIAMOND);
    IDiamondFixture constant FIXTURE = IDiamondFixture(DIAMOND);
    AggregatorHarness router;
    address recipient;
    address owner;
    address[3] assets = [NATIVE, BTCB, NVDAB];

    receive() external payable {}

    function setUp() public {
        assertEq(block.chainid, 56);
        assertTrue(POOL.paused(), "expected pinned deployment to be paused");
        router = new AggregatorHarness();
        recipient = makeAddr("recipient");
        owner = FIXTURE.owner();
        deal(address(this), 50 ether);
        deal(USDT, address(this), 10_000 ether);
        deal(BTCB, address(this), 1 ether);
        deal(NVDAB, address(this), 10 ether);

        deal(DIAMOND, 3 ether);
        deal(BTCB, DIAMOND, 0.1 ether);
        deal(NVDAB, DIAMOND, 10 ether);
        FIXTURE.sync(NATIVE);
        FIXTURE.sync(BTCB);
        FIXTURE.sync(NVDAB);

        vm.startPrank(owner);
        FIXTURE.unpause();
        for (uint256 i; i < assets.length; ++i) {
            FIXTURE.setLanePaused(assets[i], false);
        }
        vm.stopPrank();

        uint40 pushDeadline = uint40(block.number + 120);
        IDiamondFixture.ConfigUpdate[] memory settings = new IDiamondFixture.ConfigUpdate[](3);
        IDiamondFixture.Price[] memory prices = new IDiamondFixture.Price[](3);
        uint40[3] memory syntheticPrices = [uint40(650_000_000), 95_000_000_000, 180_000_000];
        for (uint256 i; i < assets.length; ++i) {
            settings[i] = IDiamondFixture.ConfigUpdate(
                assets[i], IDiamondFixture.Config(1000, 2000, 5000, 5000, 25, 4975), 63, pushDeadline
            );
            prices[i] = IDiamondFixture.Price(assets[i], syntheticPrices[i]);
        }
        address operator = FIXTURE.OPERATOR_1();
        vm.startPrank(operator);
        FIXTURE.updateCurves_0x01b3aa9c(pushDeadline, settings, prices);
        FIXTURE.update_0x102f01b9f(pushDeadline, prices);
        vm.stopPrank();

        IERC20Route(USDT).approve(address(router), type(uint256).max);
        IERC20Route(BTCB).approve(address(router), type(uint256).max);
        IERC20Route(NVDAB).approve(address(router), type(uint256).max);
    }

    function _checkV1Sale(uint256 size) private {
        uint256 legacy = router.quoteV1Native(size, true);
        assertGt(legacy, 0, "legacy pool must be available");
        uint256 initial = _balance(USDT, recipient);
        assertEq(router.swapV1Native{value: size}(recipient, legacy), legacy);
        assertEq(_balance(USDT, recipient) - initial, legacy);
    }

    function testV1AndV2CoexistOnSameRouter() public {
        uint256 size = 0.01 ether;
        _checkV1Sale(size);
        _checkExactIn(NATIVE, USDT, size);
        uint256 cashIn = 5 ether;
        uint256 buyQuote = router.quoteV1Native(cashIn, false);
        uint256 nativeBefore = recipient.balance;
        assertGt(buyQuote, 0);
        assertEq(router.buyV1Native(cashIn, recipient, buyQuote), buyQuote);
        assertEq(recipient.balance - nativeBefore, buyQuote);
        _checkExactIn(USDT, NATIVE, cashIn);
    }

    function testExactInBothDirectionsAllLanes() public {
        for (uint256 i; i < assets.length; ++i) {
            _checkExactIn(assets[i], USDT, i == 1 ? 0.0001 ether : 0.01 ether);
            _checkExactIn(USDT, assets[i], 5 ether);
        }
    }

    function testExactOutBothDirectionsAllLanesAndRefunds() public {
        for (uint256 i; i < assets.length; ++i) {
            _checkExactOut(assets[i], USDT, 5 ether);
            _checkExactOut(USDT, assets[i], i == 1 ? 0.0001 ether : 0.01 ether);
        }
    }

    function testWrapAndUnwrapBNBAtRouterBoundary() public {
        IWrappedBNB wrapped = router.WBNB();
        uint256 amount = 0.01 ether;
        wrapped.deposit{value: amount}();
        wrapped.approve(address(router), amount);
        uint256 sellQuote = router.quoteIn(amount, NATIVE, USDT);
        uint256 cashBefore = _balance(USDT, recipient);
        assertEq(router.sellWrappedBnb(amount, recipient, sellQuote), sellQuote);
        assertEq(_balance(USDT, recipient) - cashBefore, sellQuote);
        assertEq(wrapped.balanceOf(address(this)), 0);

        uint256 cashIn = 5 ether;
        uint256 buyQuote = router.quoteIn(cashIn, USDT, NATIVE);
        assertGt(buyQuote, 0);
        assertEq(router.buyWrappedBnb(cashIn, recipient, buyQuote), buyQuote);
        assertEq(wrapped.balanceOf(recipient), buyQuote);
        assertEq(wrapped.balanceOf(address(router)), 0);
        assertEq(address(router).balance, 0);
    }

    function testPartnerMarkupQuoteMatchesRouterExecution() public {
        uint256 amount = 0.01 ether;
        uint256 beforeMarkup = router.quoteIn(amount, NATIVE, USDT);
        vm.prank(owner);
        FIXTURE.setPartnerInfo(address(router), USDT, 500000, 10000, owner);
        uint256 afterMarkup = router.quoteIn(amount, NATIVE, USDT);
        assertGt(afterMarkup, 0);
        assertLt(afterMarkup, beforeMarkup);
        _checkExactIn(NATIVE, USDT, amount);
    }

    function testPermit2ExactInputAndExactOutputWithRealPermit2() public {
        (address signer, uint256 privateKey) = makeAddrAndKey("local Permit2 signer");
        deal(USDT, signer, 50 ether);
        vm.prank(signer);
        IERC20Route(USDT).approve(PERMIT2, 50 ether);
        uint256 input = 5 ether;
        vm.prank(signer);
        uint256 expectedOut = POOL.quoteExactIn(input, USDT, BTCB);
        assertGt(expectedOut, 0);
        IDiamondPermit.Permit memory exactInPermit = _permit(input, 1);
        bytes memory signature = _signPermit(privateKey, exactInPermit);
        IDiamondTrading.ExactIn memory order =
            IDiamondTrading.ExactIn(USDT, BTCB, recipient, input, expectedOut, block.timestamp);
        vm.prank(signer);
        assertEq(IDiamondPermit(DIAMOND).swapExactIn(order, exactInPermit, signature), expectedOut);
        assertEq(_balance(BTCB, recipient), expectedOut);
        order.amountOutMinimum = 0;
        vm.prank(signer);
        vm.expectRevert(bytes4(keccak256("InvalidNonce()")));
        IDiamondPermit(DIAMOND).swapExactIn(order, exactInPermit, signature);

        uint256 output = 0.01 ether;
        vm.prank(signer);
        uint256 expectedIn = POOL.quoteExactOut(output, USDT, NVDAB);
        assertGt(expectedIn, 0);
        uint256 maxIn = expectedIn + 1 ether;
        IDiamondPermit.Permit memory exactOutPermit = _permit(maxIn, 2);
        signature = _signPermit(privateKey, exactOutPermit);
        vm.prank(signer);
        assertEq(
            IDiamondPermit(DIAMOND)
                .swapExactOut(
                    IDiamondTrading.ExactOut(USDT, NVDAB, recipient, output, maxIn, block.timestamp),
                    exactOutPermit,
                    signature
                ),
            expectedIn
        );
        assertEq(_balance(NVDAB, recipient), output);
        assertEq(_balance(USDT, signer), 50 ether - input - expectedIn);
    }

    function testV2LanesHaveUniqueIdsAndOneCashReserve() public {
        assertEq(POOL.laneId(NATIVE), 0);
        assertEq(POOL.laneId(BTCB), 2);
        assertEq(POOL.laneId(NVDAB), 1);
        uint256 cashBefore = _reserve(USDT);
        uint256 btcBefore = _reserve(BTCB);
        uint256 nvdaBefore = _reserve(NVDAB);
        uint256 bnbBefore = _reserve(NATIVE);
        _checkExactIn(NATIVE, USDT, 0.01 ether);
        uint256 cashAfterFirst = _reserve(USDT);
        assertLt(cashAfterFirst, cashBefore);
        assertEq(_reserve(BTCB), btcBefore);
        assertEq(_reserve(NVDAB), nvdaBefore);
        assertEq(_reserve(NATIVE), bnbBefore + 0.01 ether);
        _checkExactIn(BTCB, USDT, 0.0001 ether);
        assertLt(_reserve(USDT), cashAfterFirst);
        assertEq(_reserve(NVDAB), nvdaBefore);
    }

    function testCashCapacityChangesForOtherLaneAfterFirstLeg() public {
        uint256 amountOut = 600 ether;
        assertGt(router.quoteOut(amountOut, NATIVE, USDT), 0);
        assertGt(router.quoteOut(amountOut, BTCB, USDT), 0);
        _checkExactOut(NATIVE, USDT, amountOut);
        assertLt(_reserve(USDT), amountOut);
        assertEq(router.quoteOut(amountOut, BTCB, USDT), 0);
        assertGt(router.quoteOut(50 ether, BTCB, USDT), 0);
    }

    function testRouterSkipsPausedV1() public {
        vm.mockCall(address(router.V1()), abi.encodeCall(IV1Trading.paused, ()), abi.encode(true));
        assertEq(router.quoteV1Native(0.01 ether, true), 0);
        assertEq(router.quoteV1Native(5 ether, false), 0);
        assertGt(router.quoteIn(0.01 ether, NATIVE, USDT), 0);
    }

    function testRouterSkipsStaleV1() public {
        vm.mockCall(address(router.V1()), abi.encodeCall(IV1Trading.isFresh, ()), abi.encode(false));
        assertEq(router.quoteV1Native(0.01 ether, true), 0);
        assertEq(router.quoteV1Native(5 ether, false), 0);
        assertGt(router.quoteIn(0.01 ether, NATIVE, USDT), 0);
    }

    function testLanePauseDoesNotDisableOtherLaneOrLegacy() public {
        vm.prank(owner);
        FIXTURE.setLanePaused(NATIVE, true);
        assertEq(router.quoteIn(0.01 ether, NATIVE, USDT), 0);
        assertEq(router.quoteOut(0.01 ether, USDT, NATIVE), 0);
        assertGt(router.quoteIn(0.0001 ether, BTCB, USDT), 0);
        _checkV1Sale(0.01 ether);
        vm.expectRevert();
        router.swapIn{value: 0.01 ether}(
            IDiamondTrading.ExactIn(NATIVE, USDT, recipient, 0.01 ether, 1, block.timestamp)
        );
    }

    function testStalePriceRejectsQuotesInBothModes() public {
        uint256 limit = POOL.latestUpdateBlock(NATIVE) + POOL.blockDelay(NATIVE);
        vm.roll(limit + 1);
        assertEq(router.quoteIn(0.01 ether, NATIVE, USDT), 0);
        assertEq(router.quoteOut(0.01 ether, USDT, NATIVE), 0);
    }

    function testGlobalPauseRejectsV2ButLeavesV1Available() public {
        assertGt(router.quoteIn(0.0001 ether, BTCB, USDT), 0);
        assertGt(router.quoteOut(0.01 ether, USDT, NVDAB), 0);
        vm.prank(owner);
        (bool ok,) = DIAMOND.call(abi.encodeWithSignature("pause()"));
        assertTrue(ok);
        assertTrue(POOL.paused());
        assertGt(POOL.quoteExactIn(0.0001 ether, BTCB, USDT), 0, "fresh raw quote survives global pause");
        assertGt(POOL.quoteExactOut(0.01 ether, USDT, NVDAB), 0, "fresh raw quote survives global pause");
        assertEq(router.quoteIn(0.0001 ether, BTCB, USDT), 0);
        assertEq(router.quoteOut(0.01 ether, USDT, NVDAB), 0);
        _checkV1Sale(0.01 ether);
        vm.expectRevert(bytes4(keccak256("EnforcedPause()")));
        router.swapIn{value: 0.01 ether}(
            IDiamondTrading.ExactIn(NATIVE, USDT, recipient, 0.01 ether, 1, block.timestamp)
        );
    }

    function testSlippageAndDeadlineRejectWithoutChangingBalances() public {
        uint256 inAmount = 0.01 ether;
        uint256 outQuote = router.quoteIn(inAmount, NATIVE, USDT);
        uint256 cashStart = _reserve(USDT);
        uint256 recipientStart = _balance(USDT, recipient);
        vm.expectRevert(bytes4(keccak256("InsufficientAmountOut()")));
        router.swapIn{value: inAmount}(
            IDiamondTrading.ExactIn(NATIVE, USDT, recipient, inAmount, outQuote + 1, block.timestamp)
        );
        vm.expectRevert(bytes4(keccak256("SwapDeadlineExpired()")));
        router.swapIn{value: inAmount}(
            IDiamondTrading.ExactIn(NATIVE, USDT, recipient, inAmount, outQuote, block.timestamp - 1)
        );
        uint256 exactOut = 0.01 ether;
        uint256 inQuote = router.quoteOut(exactOut, USDT, NATIVE);
        assertGt(inQuote, 1);
        vm.expectRevert(bytes4(keccak256("ExcessiveAmountIn()")));
        router.swapOut(IDiamondTrading.ExactOut(USDT, NATIVE, recipient, exactOut, inQuote - 1, block.timestamp));
        assertEq(_reserve(USDT), cashStart);
        assertEq(_balance(USDT, recipient), recipientStart);
    }

    function _checkExactIn(address assetIn, address assetOut, uint256 amountIn) internal {
        uint256 expected = router.quoteIn(amountIn, assetIn, assetOut);
        assertGt(expected, 0, "exact-input quote");
        uint256 payerStart = _balance(assetIn, address(this));
        uint256 recipientStart = _balance(assetOut, recipient);
        vm.recordLogs();
        uint256 paid = router.swapIn{value: assetIn == NATIVE ? amountIn : 0}(
            IDiamondTrading.ExactIn(assetIn, assetOut, recipient, amountIn, expected, block.timestamp)
        );
        assertEq(paid, expected, "exact-input output");
        assertEq(_balance(assetOut, recipient) - recipientStart, expected);
        assertEq(payerStart - _balance(assetIn, address(this)), amountIn);
        _checkEvent(vm.getRecordedLogs(), assetIn, assetOut, true, amountIn, expected);
    }

    function _checkExactOut(address assetIn, address assetOut, uint256 amountOut) internal {
        uint256 expected = router.quoteOut(amountOut, assetIn, assetOut);
        assertGt(expected, 0, "exact-output quote");
        uint256 maxIn = expected + expected / 100 + 1;
        uint256 payerStart = _balance(assetIn, address(this));
        uint256 recipientStart = _balance(assetOut, recipient);
        uint256 routerStart = _balance(assetIn, address(router));
        vm.recordLogs();
        uint256 paid = router.swapOut{value: assetIn == NATIVE ? maxIn : 0}(
            IDiamondTrading.ExactOut(assetIn, assetOut, recipient, amountOut, maxIn, block.timestamp)
        );
        assertEq(paid, expected, "exact-output input");
        assertEq(_balance(assetOut, recipient) - recipientStart, amountOut);
        assertEq(payerStart - _balance(assetIn, address(this)), expected);
        assertEq(_balance(assetIn, address(router)), routerStart);
        _checkEvent(vm.getRecordedLogs(), assetIn, assetOut, false, expected, amountOut);
    }

    function _checkEvent(
        Vm.Log[] memory logs,
        address assetIn,
        address assetOut,
        bool exactIn,
        uint256 spent,
        uint256 got
    ) internal view {
        uint256 matches;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != DIAMOND || logs[i].topics[0] != SWAP_TOPIC) continue;
            ++matches;
            assertEq(logs[i].topics[1], bytes32(uint256(uint160(address(router)))));
            assertEq(logs[i].topics[2], bytes32(uint256(uint160(assetIn))));
            assertEq(logs[i].topics[3], bytes32(uint256(uint160(assetOut))));
            (bool isExactIn, uint256 amountIn, uint256 amountOut,,,,) =
                abi.decode(logs[i].data, (bool, uint256, uint256, int256, uint256, uint256, uint32));
            assertEq(isExactIn, exactIn);
            assertEq(amountIn, spent);
            assertEq(amountOut, got);
        }
        assertEq(matches, 1);
    }

    function _reserve(address asset) internal view returns (uint256 amount) {
        (amount,,,,) = POOL.reserves(asset);
    }

    function _permit(uint256 amount, uint256 nonce) internal view returns (IDiamondPermit.Permit memory) {
        return IDiamondPermit.Permit(IDiamondPermit.Permissions(USDT, amount), nonce, block.timestamp + 120);
    }

    function _signPermit(uint256 key, IDiamondPermit.Permit memory permit) internal view returns (bytes memory) {
        bytes32 permissions = keccak256(
            abi.encode(
                keccak256("TokenPermissions(address token,uint256 amount)"),
                permit.permitted.token,
                permit.permitted.amount
            )
        );
        bytes32 payload = keccak256(
            abi.encode(
                keccak256(
                    "PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)"
                ),
                permissions,
                DIAMOND,
                permit.nonce,
                permit.deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", IPermit2Domain(PERMIT2).DOMAIN_SEPARATOR(), payload));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _balance(address asset, address account) internal view returns (uint256) {
        return asset == NATIVE ? account.balance : IERC20Route(asset).balanceOf(account);
    }
}
