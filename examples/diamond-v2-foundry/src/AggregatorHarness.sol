// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20Route {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
}

interface IDiamondTrading {
    struct ExactIn {
        address assetIn;
        address assetOut;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint256 deadline;
    }

    struct ExactOut {
        address assetIn;
        address assetOut;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
        uint256 deadline;
    }
    function quoteExactIn(uint256 amountIn, address assetIn, address assetOut) external view returns (uint256);
    function quoteExactOut(uint256 amountOut, address assetIn, address assetOut) external view returns (uint256);
    function swapExactIn(ExactIn calldata input) external payable returns (uint256);
    function swapExactOut(ExactOut calldata input) external payable returns (uint256);
    function paused() external view returns (bool);
    function lanePaused(address asset) external view returns (bool);
    function latestUpdateBlock(address asset) external view returns (uint256);
    function blockDelay(address asset) external view returns (uint256);
    function laneId(address asset) external view returns (uint64);
    function reserves(address asset) external view returns (uint128, uint128, uint128, uint128, uint128);
}

interface IV1Trading {
    function paused() external view returns (bool);
    function isFresh() external view returns (bool);
    function quoteExactIn(address tokenIn, address tokenOut, uint256 amountIn) external view returns (uint256);
    function swapExactIn(IDiamondTrading.ExactIn calldata input) external returns (uint256);
    function swapExactInNative(address tokenOut, address recipient, uint256 minimum, uint256 deadline)
        external
        payable
        returns (uint256);
}

interface IWrappedBNB is IERC20Route {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
}

contract AggregatorHarness {
    address public constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address public constant CASH = 0x55d398326f99059fF775485246999027B3197955;
    IWrappedBNB public constant WBNB = IWrappedBNB(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IDiamondTrading public constant DIAMOND = IDiamondTrading(0x00008A130e1a6B9195c17818cACF5d9990AA1B99);
    IV1Trading public constant V1 = IV1Trading(0x00007904d186680C709519e71f4Dc3e2DF8f1b99);
    receive() external payable {}

    function quoteV1Native(uint256 amount, bool sellNative) external view returns (uint256) {
        if (V1.paused() || !V1.isFresh()) return 0;
        return sellNative ? V1.quoteExactIn(address(0), CASH, amount) : V1.quoteExactIn(CASH, address(0), amount);
    }

    function swapV1Native(address recipient, uint256 minAmount) external payable returns (uint256) {
        return V1.swapExactInNative{value: msg.value}(CASH, recipient, minAmount, block.timestamp);
    }

    function buyV1Native(uint256 cashIn, address recipient, uint256 minAmount) external returns (uint256 nativeOut) {
        require(IERC20Route(CASH).transferFrom(msg.sender, address(this), cashIn));
        require(IERC20Route(CASH).approve(address(V1), cashIn));
        nativeOut =
            V1.swapExactIn(IDiamondTrading.ExactIn(CASH, address(0), recipient, cashIn, minAmount, block.timestamp));
        require(IERC20Route(CASH).approve(address(V1), 0));
    }

    function quoteIn(uint256 amount, address assetIn, address assetOut) public view returns (uint256) {
        if (!_laneOpen(assetIn, assetOut)) return 0;
        return DIAMOND.quoteExactIn(amount, assetIn, assetOut);
    }

    function quoteOut(uint256 amount, address assetIn, address assetOut) public view returns (uint256) {
        if (!_laneOpen(assetIn, assetOut)) return 0;
        return DIAMOND.quoteExactOut(amount, assetIn, assetOut);
    }

    function _laneOpen(address assetIn, address assetOut) private view returns (bool) {
        address lane = assetIn == CASH ? assetOut : assetIn;
        return !DIAMOND.paused() && !DIAMOND.lanePaused(lane);
    }

    function swapIn(IDiamondTrading.ExactIn calldata order) external payable returns (uint256 amountOut) {
        _pull(order.assetIn, order.amountIn);
        amountOut = DIAMOND.swapExactIn{value: msg.value}(order);
        if (order.assetIn != NATIVE) require(IERC20Route(order.assetIn).approve(address(DIAMOND), 0));
    }

    function swapOut(IDiamondTrading.ExactOut calldata order) external payable returns (uint256 amountIn) {
        _pull(order.assetIn, order.amountInMaximum);
        amountIn = DIAMOND.swapExactOut{value: msg.value}(order);
        uint256 refund = order.amountInMaximum - amountIn;
        if (order.assetIn == NATIVE) {
            if (refund != 0) {
                (bool ok,) = msg.sender.call{value: refund}("");
                require(ok);
            }
        } else {
            require(IERC20Route(order.assetIn).approve(address(DIAMOND), 0));
            if (refund != 0) require(IERC20Route(order.assetIn).transfer(msg.sender, refund));
        }
    }

    function sellWrappedBnb(uint256 amount, address recipient, uint256 minimum) external returns (uint256) {
        require(WBNB.transferFrom(msg.sender, address(this), amount));
        WBNB.withdraw(amount);
        return DIAMOND.swapExactIn{value: amount}(
            IDiamondTrading.ExactIn(NATIVE, CASH, recipient, amount, minimum, block.timestamp)
        );
    }

    function buyWrappedBnb(uint256 amount, address recipient, uint256 minimum) external returns (uint256 nativeOut) {
        _pull(CASH, amount);
        nativeOut =
            DIAMOND.swapExactIn(IDiamondTrading.ExactIn(CASH, NATIVE, address(this), amount, minimum, block.timestamp));
        require(IERC20Route(CASH).approve(address(DIAMOND), 0));
        WBNB.deposit{value: nativeOut}();
        require(WBNB.transfer(recipient, nativeOut));
    }

    function _pull(address asset, uint256 amount) private {
        if (asset == NATIVE) {
            require(msg.value == amount);
            return;
        }
        require(msg.value == 0);
        require(IERC20Route(asset).transferFrom(msg.sender, address(this), amount));
        require(IERC20Route(asset).approve(address(DIAMOND), amount));
    }
}
