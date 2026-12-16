// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface ILimERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}
interface ILimCallee {
    function limCall(address sender, uint256 amount0, uint256 amount1, bytes calldata data) external;
}

/// @title LimPair — constant-product AMM pair + LP ERC20, 0.3% swap fee (TESTNET ONLY)
/// @notice LP tokens are freely transferable (for staking) and burnable via burn().
contract LimPair {
    string public constant name = "Lim LP";
    string public constant symbol = "LIM-LP";
    uint8 public constant decimals = 18;
    uint256 public constant MINIMUM_LIQUIDITY = 1000;

    address public factory;
    address public token0;
    address public token1;

    uint112 private reserve0;
    uint112 private reserve1;
    uint32 private blockTimestampLast;
    uint256 public price0CumulativeLast;
    uint256 public price1CumulativeLast;
    uint256 public kLast;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    uint256 private unlocked = 1;
    modifier lock() {
        require(unlocked == 1, "LimPair: LOCKED");
        unlocked = 0;
        _;
        unlocked = 1;
    }

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner_, address indexed spender, uint256 value);
    event Mint(address indexed sender, uint256 amount0, uint256 amount1);
    event Burn(address indexed sender, uint256 amount0, uint256 amount1, address indexed to);
    event Swap(address indexed sender, uint256 amount0In, uint256 amount1In, uint256 amount0Out, uint256 amount1Out, address indexed to);
    event Sync(uint112 reserve0, uint112 reserve1);

    constructor() {
        factory = msg.sender;
    }

    function initialize(address token0_, address token1_) external {
        require(msg.sender == factory, "LimPair: FORBIDDEN");
        require(token0 == address(0), "LimPair: already initialized");
        token0 = token0_;
        token1 = token1_;
    }

    function getReserves() public view returns (uint112 r0, uint112 r1, uint32 ts) {
        return (reserve0, reserve1, blockTimestampLast);
    }

    // --- LP ERC20 ---
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= amount, "LimPair: insufficient allowance");
            allowance[from][msg.sender] = allowed - amount;
        }
        _transfer(from, to, amount);
        return true;
    }
    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "LimPair: transfer to zero");
        require(balanceOf[from] >= amount, "LimPair: insufficient balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
    function _mintLP(address to, uint256 amount) internal {
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }
    function _burnLP(address from, uint256 amount) internal {
        require(balanceOf[from] >= amount, "LimPair: burn exceeds balance");
        balanceOf[from] -= amount;
        totalSupply -= amount;
        emit Transfer(from, address(0), amount);
    }

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSelector(ILimERC20.transfer.selector, to, amount));
        require(ok && (data.length == 0 || abi.decode(data, (bool))), "LimPair: transfer failed");
    }

    function _update(uint256 bal0, uint256 bal1, uint112 r0, uint112 r1) internal {
        require(bal0 <= type(uint112).max && bal1 <= type(uint112).max, "LimPair: OVERFLOW");
        uint32 ts = uint32(block.timestamp % 2**32);
        uint32 elapsed = ts - blockTimestampLast; // overflow intended
        if (elapsed > 0 && r0 != 0 && r1 != 0) {
            // UQ112x112 price accumulators
            price0CumulativeLast += ((uint256(r1) << 112) / r0) * elapsed;
            price1CumulativeLast += ((uint256(r0) << 112) / r1) * elapsed;
        }
        reserve0 = uint112(bal0);
        reserve1 = uint112(bal1);
        blockTimestampLast = ts;
        emit Sync(reserve0, reserve1);
    }

    function mint(address to) external lock returns (uint256 liquidity) {
        (uint112 r0, uint112 r1, ) = getReserves();
        uint256 bal0 = ILimERC20(token0).balanceOf(address(this));
        uint256 bal1 = ILimERC20(token1).balanceOf(address(this));
        uint256 amount0 = bal0 - r0;
        uint256 amount1 = bal1 - r1;
        uint256 supply = totalSupply;
        if (supply == 0) {
            liquidity = _sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY;
            _mintLP(address(0), MINIMUM_LIQUIDITY); // permanently locked
        } else {
            uint256 liq0 = (amount0 * supply) / r0;
            uint256 liq1 = (amount1 * supply) / r1;
            liquidity = liq0 < liq1 ? liq0 : liq1;
        }
        require(liquidity > 0, "LimPair: INSUFFICIENT_LIQUIDITY_MINTED");
        _mintLP(to, liquidity);
        _update(bal0, bal1, r0, r1);
        kLast = uint256(reserve0) * reserve1;
        emit Mint(msg.sender, amount0, amount1);
    }

    function burn(address to) external lock returns (uint256 amount0, uint256 amount1) {
        (uint112 r0, uint112 r1, ) = getReserves();
        address t0 = token0;
        address t1 = token1;
        uint256 bal0 = ILimERC20(t0).balanceOf(address(this));
        uint256 bal1 = ILimERC20(t1).balanceOf(address(this));
        uint256 liquidity = balanceOf[address(this)];
        uint256 supply = totalSupply;
        require(supply > 0 && liquidity > 0, "LimPair: INSUFFICIENT_LIQUIDITY_BURNED");
        amount0 = (liquidity * bal0) / supply;
        amount1 = (liquidity * bal1) / supply;
        require(amount0 > 0 && amount1 > 0, "LimPair: INSUFFICIENT_LIQUIDITY_BURNED");
        _burnLP(address(this), liquidity);
        _safeTransfer(t0, to, amount0);
        _safeTransfer(t1, to, amount1);
        bal0 = ILimERC20(t0).balanceOf(address(this));
        bal1 = ILimERC20(t1).balanceOf(address(this));
        _update(bal0, bal1, r0, r1);
        kLast = uint256(reserve0) * reserve1;
        emit Burn(msg.sender, amount0, amount1, to);
    }

    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external lock {
        require(amount0Out > 0 || amount1Out > 0, "LimPair: INSUFFICIENT_OUTPUT_AMOUNT");
        (uint112 r0, uint112 r1, ) = getReserves();
        require(amount0Out < r0 && amount1Out < r1, "LimPair: INSUFFICIENT_LIQUIDITY");
        require(to != token0 && to != token1, "LimPair: INVALID_TO");
        if (amount0Out > 0) _safeTransfer(token0, to, amount0Out);
        if (amount1Out > 0) _safeTransfer(token1, to, amount1Out);
        if (data.length > 0) ILimCallee(to).limCall(msg.sender, amount0Out, amount1Out, data);
        (uint256 bal0, uint256 bal1, uint256 amount0In, uint256 amount1In) =
            _checkK(r0, r1, amount0Out, amount1Out);
        _update(bal0, bal1, r0, r1);
        emit Swap(msg.sender, amount0In, amount1In, amount0Out, amount1Out, to);
    }

    function _checkK(uint112 r0, uint112 r1, uint256 amount0Out, uint256 amount1Out)
        internal view returns (uint256 bal0, uint256 bal1, uint256 amount0In, uint256 amount1In)
    {
        bal0 = ILimERC20(token0).balanceOf(address(this));
        bal1 = ILimERC20(token1).balanceOf(address(this));
        amount0In = bal0 > r0 - amount0Out ? bal0 - (r0 - amount0Out) : 0;
        amount1In = bal1 > r1 - amount1Out ? bal1 - (r1 - amount1Out) : 0;
        require(amount0In > 0 || amount1In > 0, "LimPair: INSUFFICIENT_INPUT_AMOUNT");
        uint256 bal0Adj = bal0 * 1000 - amount0In * 3; // 0.3% fee
        uint256 bal1Adj = bal1 * 1000 - amount1In * 3;
        require(bal0Adj * bal1Adj >= uint256(r0) * r1 * 1000**2, "LimPair: K");
    }

    function skim(address to) external lock {
        _safeTransfer(token0, to, ILimERC20(token0).balanceOf(address(this)) - reserve0);
        _safeTransfer(token1, to, ILimERC20(token1).balanceOf(address(this)) - reserve1);
    }

    function sync() external lock {
        _update(ILimERC20(token0).balanceOf(address(this)), ILimERC20(token1).balanceOf(address(this)), reserve0, reserve1);
    }

    function _sqrt(uint256 y) internal pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = y / 2 + 1;
            while (x < z) { z = x; x = (y / x + x) / 2; }
        } else if (y != 0) {
            z = 1;
        }
    }
}
