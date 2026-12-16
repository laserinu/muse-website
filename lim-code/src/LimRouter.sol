// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IRouterERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}
interface IRouterFactory {
    function getPair(address, address) external view returns (address);
    function createPair(address, address) external returns (address);
}
interface IRouterPair {
    function token0() external view returns (address);
    function getReserves() external view returns (uint112, uint112, uint32);
    function mint(address) external returns (uint256);
    function burn(address) external returns (uint256, uint256);
    function swap(uint256, uint256, address, bytes calldata) external;
}
interface IRouterWrapped {
    function deposit() external payable;
    function withdraw(uint256) external;
    function transfer(address, uint256) external returns (bool);
}

/// @title LimRouter — V2 router, deadline + slippage checks (TESTNET ONLY)
/// @notice For LIM pairs the router AND pair must be whitelisted in LinuMuse.
contract LimRouter {
    address public immutable factory;
    address public immutable WETH; // WrappedNative

    modifier ensure(uint256 deadline) {
        require(deadline >= block.timestamp, "LimRouter: EXPIRED");
        _;
    }

    constructor(address factory_, address wrapped_) {
        require(factory_ != address(0) && wrapped_ != address(0), "LimRouter: zero addr");
        factory = factory_;
        WETH = wrapped_;
    }

    receive() external payable {
        require(msg.sender == WETH, "LimRouter: only WETH");
    }

    // --- helpers ---
    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory d) = token.call(abi.encodeWithSelector(IRouterERC20.transfer.selector, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "LimRouter: transfer failed");
    }
    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        (bool ok, bytes memory d) = token.call(abi.encodeWithSelector(IRouterERC20.transferFrom.selector, from, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "LimRouter: transferFrom failed");
    }
    function _pairFor(address tokenA, address tokenB) internal view returns (address) {
        return IRouterFactory(factory).getPair(tokenA, tokenB);
    }
    function _reserves(address tokenA, address tokenB) internal view returns (uint256 reserveA, uint256 reserveB) {
        address pair = _pairFor(tokenA, tokenB);
        require(pair != address(0), "LimRouter: PAIR_NOT_FOUND");
        (uint112 r0, uint112 r1, ) = IRouterPair(pair).getReserves();
        (reserveA, reserveB) = tokenA == IRouterPair(pair).token0() ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
    }

    function quote(uint256 amountA, uint256 reserveA, uint256 reserveB) public pure returns (uint256) {
        require(amountA > 0 && reserveA > 0 && reserveB > 0, "LimRouter: INSUFFICIENT");
        return (amountA * reserveB) / reserveA;
    }
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        require(amountIn > 0 && reserveIn > 0 && reserveOut > 0, "LimRouter: INSUFFICIENT");
        uint256 amountInWithFee = amountIn * 997;
        return (amountInWithFee * reserveOut) / (reserveIn * 1000 + amountInWithFee);
    }
    function getAmountsOut(uint256 amountIn, address[] calldata path) public view returns (uint256[] memory amounts) {
        require(path.length >= 2, "LimRouter: INVALID_PATH");
        amounts = new uint256[](path.length);
        amounts[0] = amountIn;
        for (uint256 i = 0; i < path.length - 1; i++) {
            (uint256 rIn, uint256 rOut) = _reserves(path[i], path[i + 1]);
            amounts[i + 1] = getAmountOut(amounts[i], rIn, rOut);
        }
    }

    function _addLiquidity(
        address tokenA, address tokenB,
        uint256 amountADesired, uint256 amountBDesired,
        uint256 amountAMin, uint256 amountBMin
    ) internal returns (uint256 amountA, uint256 amountB) {
        if (_pairFor(tokenA, tokenB) == address(0)) {
            IRouterFactory(factory).createPair(tokenA, tokenB);
        }
        (uint256 reserveA, uint256 reserveB) = _reserves(tokenA, tokenB);
        if (reserveA == 0 && reserveB == 0) {
            (amountA, amountB) = (amountADesired, amountBDesired);
        } else {
            uint256 amountBOptimal = quote(amountADesired, reserveA, reserveB);
            if (amountBOptimal <= amountBDesired) {
                require(amountBOptimal >= amountBMin, "LimRouter: INSUFFICIENT_B_AMOUNT");
                (amountA, amountB) = (amountADesired, amountBOptimal);
            } else {
                uint256 amountAOptimal = quote(amountBDesired, reserveB, reserveA);
                require(amountAOptimal <= amountADesired && amountAOptimal >= amountAMin, "LimRouter: INSUFFICIENT_A_AMOUNT");
                (amountA, amountB) = (amountAOptimal, amountBDesired);
            }
        }
    }

    function addLiquidity(
        address tokenA, address tokenB,
        uint256 amountADesired, uint256 amountBDesired,
        uint256 amountAMin, uint256 amountBMin,
        address to, uint256 deadline
    ) external ensure(deadline) returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        (amountA, amountB) = _addLiquidity(tokenA, tokenB, amountADesired, amountBDesired, amountAMin, amountBMin);
        address pair = _pairFor(tokenA, tokenB);
        _safeTransferFrom(tokenA, msg.sender, pair, amountA);
        _safeTransferFrom(tokenB, msg.sender, pair, amountB);
        liquidity = IRouterPair(pair).mint(to);
    }

    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountETHMin,
        address to, uint256 deadline
    ) external payable ensure(deadline) returns (uint256 amountToken, uint256 amountETH, uint256 liquidity) {
        (amountToken, amountETH) = _addLiquidity(token, WETH, amountTokenDesired, msg.value, amountTokenMin, amountETHMin);
        address pair = _pairFor(token, WETH);
        _safeTransferFrom(token, msg.sender, pair, amountToken);
        IRouterWrapped(WETH).deposit{value: amountETH}();
        require(IRouterWrapped(WETH).transfer(pair, amountETH), "LimRouter: WETH transfer failed");
        liquidity = IRouterPair(pair).mint(to);
        if (msg.value > amountETH) {
            (bool ok, ) = payable(msg.sender).call{value: msg.value - amountETH}("");
            require(ok, "LimRouter: ETH refund failed");
        }
    }

    function removeLiquidity(
        address tokenA, address tokenB, uint256 liquidity,
        uint256 amountAMin, uint256 amountBMin,
        address to, uint256 deadline
    ) public ensure(deadline) returns (uint256 amountA, uint256 amountB) {
        address pair = _pairFor(tokenA, tokenB);
        require(pair != address(0), "LimRouter: PAIR_NOT_FOUND");
        _safeTransferFrom(pair, msg.sender, pair, liquidity);
        (uint256 amount0, uint256 amount1) = IRouterPair(pair).burn(to);
        (amountA, amountB) = tokenA == IRouterPair(pair).token0() ? (amount0, amount1) : (amount1, amount0);
        require(amountA >= amountAMin, "LimRouter: INSUFFICIENT_A_AMOUNT");
        require(amountB >= amountBMin, "LimRouter: INSUFFICIENT_B_AMOUNT");
    }

    function removeLiquidityETH(
        address token, uint256 liquidity,
        uint256 amountTokenMin, uint256 amountETHMin,
        address to, uint256 deadline
    ) external ensure(deadline) returns (uint256 amountToken, uint256 amountETH) {
        (amountToken, amountETH) = removeLiquidity(token, WETH, liquidity, amountTokenMin, amountETHMin, address(this), deadline);
        _safeTransfer(token, to, amountToken);
        IRouterWrapped(WETH).withdraw(amountETH);
        (bool ok, ) = payable(to).call{value: amountETH}("");
        require(ok, "LimRouter: ETH send failed");
    }

    function _swap(uint256[] memory amounts, address[] calldata path, address to) internal {
        for (uint256 i = 0; i < path.length - 1; i++) {
            (address input, address output) = (path[i], path[i + 1]);
            address pair = _pairFor(input, output);
            uint256 amountOut = amounts[i + 1];
            (uint256 amount0Out, uint256 amount1Out) =
                input == IRouterPair(pair).token0() ? (uint256(0), amountOut) : (amountOut, uint256(0));
            address to_ = i < path.length - 2 ? _pairFor(output, path[i + 2]) : to;
            IRouterPair(pair).swap(amount0Out, amount1Out, to_, "");
        }
    }

    function swapExactTokensForTokens(
        uint256 amountIn, uint256 amountOutMin, address[] calldata path, address to, uint256 deadline
    ) external ensure(deadline) returns (uint256[] memory amounts) {
        amounts = getAmountsOut(amountIn, path);
        require(amounts[amounts.length - 1] >= amountOutMin, "LimRouter: INSUFFICIENT_OUTPUT_AMOUNT");
        _safeTransferFrom(path[0], msg.sender, _pairFor(path[0], path[1]), amounts[0]);
        _swap(amounts, path, to);
    }

    function swapExactETHForTokens(
        uint256 amountOutMin, address[] calldata path, address to, uint256 deadline
    ) external payable ensure(deadline) returns (uint256[] memory amounts) {
        require(path[0] == WETH, "LimRouter: INVALID_PATH");
        amounts = getAmountsOut(msg.value, path);
        require(amounts[amounts.length - 1] >= amountOutMin, "LimRouter: INSUFFICIENT_OUTPUT_AMOUNT");
        IRouterWrapped(WETH).deposit{value: msg.value}();
        require(IRouterWrapped(WETH).transfer(_pairFor(path[0], path[1]), amounts[0]), "LimRouter: WETH transfer failed");
        _swap(amounts, path, to);
    }

    function swapExactTokensForETH(
        uint256 amountIn, uint256 amountOutMin, address[] calldata path, address to, uint256 deadline
    ) external ensure(deadline) returns (uint256[] memory amounts) {
        require(path[path.length - 1] == WETH, "LimRouter: INVALID_PATH");
        amounts = getAmountsOut(amountIn, path);
        require(amounts[amounts.length - 1] >= amountOutMin, "LimRouter: INSUFFICIENT_OUTPUT_AMOUNT");
        _safeTransferFrom(path[0], msg.sender, _pairFor(path[0], path[1]), amounts[0]);
        _swap(amounts, path, address(this));
        IRouterWrapped(WETH).withdraw(amounts[amounts.length - 1]);
        (bool ok, ) = payable(to).call{value: amounts[amounts.length - 1]}("");
        require(ok, "LimRouter: ETH send failed");
    }
}
