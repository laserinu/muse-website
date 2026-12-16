// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IBridgeLIM {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function mint(address, uint256) external;
    function burn(uint256) external;
}

/// @title LimBridge — lock/mint + burn/unlock LIM bridge (TESTNET ONLY)
/// @notice Source chain: lock() escrows LIM here. Destination chain: a relayer
///         calls mintWrapped() (bridge must be a LIM minter there). Returning:
///         burnForUnlock() burns wrapped LIM; relayer calls unlock() on source
///         to release escrow. Replay protection: the contract itself hashes
///         (kind, srcChain, thisChain, nonce, to, amount) and each hash can be
///         processed once — a relayer cannot replay with a different hash.
///         This contract must be whitelisted in LinuMuse on every chain.
contract LimBridge {
    address public owner;
    address public immutable lim;
    mapping(address => bool) public isRelayer;
    mapping(bytes32 => bool) public processed;
    uint256 public outboundNonce;
    bool public paused;

    event Locked(uint256 indexed srcChain, uint256 indexed destChain, address indexed to, uint256 amount, uint256 nonce);
    event Burned(uint256 indexed srcChain, uint256 indexed destChain, address indexed to, uint256 amount, uint256 nonce);
    event Minted(uint256 indexed srcChain, uint256 indexed destChain, address indexed to, uint256 amount, uint256 nonce);
    event Unlocked(uint256 indexed srcChain, uint256 indexed destChain, address indexed to, uint256 amount, uint256 nonce);
    event RelayerSet(address indexed relayer, bool allowed);
    event Paused(bool paused);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "Bridge: not owner");
        _;
    }
    modifier onlyRelayer() {
        require(msg.sender == owner || isRelayer[msg.sender], "Bridge: not relayer");
        _;
    }
    modifier whenNotPaused() {
        require(!paused, "Bridge: paused");
        _;
    }

    constructor(address lim_) {
        require(lim_ != address(0), "Bridge: zero LIM");
        owner = msg.sender;
        lim = lim_;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Bridge: zero owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setRelayer(address relayer, bool allowed) external onlyOwner {
        require(relayer != address(0), "Bridge: zero relayer");
        isRelayer[relayer] = allowed;
        emit RelayerSet(relayer, allowed);
    }

    function setPaused(bool paused_) external onlyOwner {
        paused = paused_;
        emit Paused(paused_);
    }

    function messageHash(string memory kind, uint256 srcChain, uint256 nonce, address to, uint256 amount)
        public view returns (bytes32)
    {
        return keccak256(abi.encode(kind, srcChain, block.chainid, nonce, to, amount));
    }

    /// @notice Lock LIM here for minting on destChain. Approve LIM to bridge first.
    function lock(uint256 destChain, address to, uint256 amount) external whenNotPaused returns (uint256 nonce) {
        require(amount > 0 && to != address(0), "Bridge: bad amount/to");
        require(destChain != block.chainid, "Bridge: same chain");
        _safeTransferFrom(msg.sender, address(this), amount);
        nonce = outboundNonce++;
        emit Locked(block.chainid, destChain, to, amount, nonce);
    }

    /// @notice Burn wrapped LIM here for unlocking on destChain. Approve first.
    function burnForUnlock(uint256 destChain, address to, uint256 amount) external whenNotPaused returns (uint256 nonce) {
        require(amount > 0 && to != address(0), "Bridge: bad amount/to");
        require(destChain != block.chainid, "Bridge: same chain");
        _safeTransferFrom(msg.sender, address(this), amount);
        IBridgeLIM(lim).burn(amount); // burns bridge's own balance just received
        nonce = outboundNonce++;
        emit Burned(block.chainid, destChain, to, amount, nonce);
    }

    /// @notice Relayer mints wrapped LIM against a Locked event on srcChain.
    function mintWrapped(uint256 srcChain, uint256 nonce, address to, uint256 amount) external onlyRelayer whenNotPaused {
        require(amount > 0 && to != address(0), "Bridge: bad amount/to");
        bytes32 h = messageHash("MINT", srcChain, nonce, to, amount);
        require(!processed[h], "Bridge: already processed");
        processed[h] = true;
        IBridgeLIM(lim).mint(to, amount);
        emit Minted(srcChain, block.chainid, to, amount, nonce);
    }

    /// @notice Relayer releases escrowed LIM against a Burned event on srcChain.
    function unlock(uint256 srcChain, uint256 nonce, address to, uint256 amount) external onlyRelayer whenNotPaused {
        require(amount > 0 && to != address(0), "Bridge: bad amount/to");
        bytes32 h = messageHash("UNLOCK", srcChain, nonce, to, amount);
        require(!processed[h], "Bridge: already processed");
        require(IBridgeLIM(lim).balanceOf(address(this)) >= amount, "Bridge: insufficient escrow");
        processed[h] = true;
        _safeTransfer(to, amount);
        emit Unlocked(srcChain, block.chainid, to, amount, nonce);
    }

    function _safeTransfer(address to, uint256 amount) internal {
        (bool ok, bytes memory d) = lim.call(abi.encodeWithSelector(IBridgeLIM.transfer.selector, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "Bridge: transfer failed");
    }
    function _safeTransferFrom(address from, address to, uint256 amount) internal {
        (bool ok, bytes memory d) = lim.call(abi.encodeWithSelector(IBridgeLIM.transferFrom.selector, from, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "Bridge: transferFrom failed");
    }
}
