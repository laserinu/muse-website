// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title LinuMuse (LIM) — soulbound ERC20-style token (TESTNET ONLY)
/// @notice User-to-user transfers are blocked. Transfers are allowed only when
///         either side is the owner or a whitelisted contract (DEX pair/router,
///         bridge, staking), so DEX/bridge/staking flows work while LIM stays
///         soulbound between users. Minting is owner + owner-appointed minters
///         (e.g. the bridge on a destination chain).
contract LinuMuse {
    string public constant name = "Linu Muse";
    string public constant symbol = "LIM";
    uint8 public constant decimals = 18;

    address public owner;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public whitelisted;
    mapping(address => bool) public isMinter;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner_, address indexed spender, uint256 value);
    event Whitelisted(address indexed account, bool allowed);
    event MinterSet(address indexed account, bool allowed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "LIM: not owner");
        _;
    }

    constructor() {
        owner = msg.sender;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "LIM: zero owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setWhitelisted(address account, bool allowed) external onlyOwner {
        require(account != address(0), "LIM: zero addr");
        whitelisted[account] = allowed;
        emit Whitelisted(account, allowed);
    }

    /// @notice Appoint minters (e.g. LimBridge for mintWrapped on destination chain).
    function setMinter(address account, bool allowed) external onlyOwner {
        require(account != address(0), "LIM: zero addr");
        isMinter[account] = allowed;
        emit MinterSet(account, allowed);
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == owner || isMinter[msg.sender], "LIM: not minter");
        require(to != address(0), "LIM: mint to zero");
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    /// @notice Burn caller's own LIM.
    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }

    /// @notice Owner-only burn from an account (e.g. admin cleanup).
    function burn(address from, uint256 amount) external onlyOwner {
        _burn(from, amount);
    }

    function _burn(address from, uint256 amount) internal {
        require(balanceOf[from] >= amount, "LIM: burn exceeds balance");
        balanceOf[from] -= amount;
        totalSupply -= amount;
        emit Transfer(from, address(0), amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function _soulboundCheck(address from, address to) internal view {
        if (from == owner || to == owner) return;
        if (whitelisted[from] || whitelisted[to]) return;
        revert("LIM: soulbound transfer blocked");
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= amount, "LIM: insufficient allowance");
            allowance[from][msg.sender] = allowed - amount;
        }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "LIM: transfer to zero");
        _soulboundCheck(from, to);
        require(balanceOf[from] >= amount, "LIM: insufficient balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}
