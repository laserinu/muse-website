// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title LinuMuseNFT (LIM) — soulbound ERC721, minimal, no external deps (TESTNET ONLY)
/// @notice Transfers are always blocked; only mint (owner) and burn
///         (token owner or contract owner) move tokens.
contract LinuMuseNFT {
    string public constant name = "Linu Muse";
    string public constant symbol = "LIM";
    address public owner;
    string public baseURI;
    uint256 public nextTokenId = 1;
    uint256 public totalSupply;

    mapping(uint256 => address) private _owners;
    mapping(address => uint256) private _balances;
    mapping(uint256 => string) private _tokenURIs;
    mapping(uint256 => address) private _tokenApprovals;
    mapping(address => mapping(address => bool)) private _operatorApprovals;

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner_, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner_, address indexed operator, bool approved);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event BaseURISet(string baseURI);

    modifier onlyOwner() {
        require(msg.sender == owner, "NFT: not owner");
        _;
    }

    constructor(string memory baseURI_) {
        owner = msg.sender;
        baseURI = baseURI_;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "NFT: zero owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setBaseURI(string calldata baseURI_) external onlyOwner {
        baseURI = baseURI_;
        emit BaseURISet(baseURI_);
    }

    function balanceOf(address account) external view returns (uint256) {
        require(account != address(0), "NFT: zero addr");
        return _balances[account];
    }

    function ownerOf(uint256 tokenId) public view returns (address) {
        address o = _owners[tokenId];
        require(o != address(0), "NFT: nonexistent token");
        return o;
    }

    function exists(uint256 tokenId) external view returns (bool) {
        return _owners[tokenId] != address(0);
    }

    /// @notice Per-token URI if set at mint, else baseURI + tokenId (decimal).
    function tokenURI(uint256 tokenId) external view returns (string memory) {
        require(_owners[tokenId] != address(0), "NFT: nonexistent token");
        string memory uri = _tokenURIs[tokenId];
        if (bytes(uri).length > 0) return uri;
        if (bytes(baseURI).length > 0) return string.concat(baseURI, _toString(tokenId));
        return "";
    }

    function mint(address to, string calldata uri) external onlyOwner returns (uint256 tokenId) {
        require(to != address(0), "NFT: mint to zero");
        tokenId = nextTokenId++;
        _owners[tokenId] = to;
        _balances[to] += 1;
        totalSupply += 1;
        if (bytes(uri).length > 0) _tokenURIs[tokenId] = uri;
        emit Transfer(address(0), to, tokenId);
    }

    function burn(uint256 tokenId) external {
        address o = ownerOf(tokenId);
        require(msg.sender == o || msg.sender == owner, "NFT: not token/contract owner");
        delete _tokenApprovals[tokenId];
        delete _tokenURIs[tokenId];
        delete _owners[tokenId];
        _balances[o] -= 1;
        totalSupply -= 1;
        emit Transfer(o, address(0), tokenId);
    }

    // --- ERC721 approval surface (kept for interface compliance; transfers still blocked) ---
    function approve(address approved, uint256 tokenId) external {
        address o = ownerOf(tokenId);
        require(msg.sender == o || _operatorApprovals[o][msg.sender], "NFT: not authorized");
        _tokenApprovals[tokenId] = approved;
        emit Approval(o, approved, tokenId);
    }

    function getApproved(uint256 tokenId) external view returns (address) {
        require(_owners[tokenId] != address(0), "NFT: nonexistent token");
        return _tokenApprovals[tokenId];
    }

    function setApprovalForAll(address operator, bool approved) external {
        require(operator != msg.sender, "NFT: approve self");
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function isApprovedForAll(address account, address operator) external view returns (bool) {
        return _operatorApprovals[account][operator];
    }

    // --- Soulbound: all transfers revert ---
    function transferFrom(address, address, uint256) external pure {
        revert("NFT: soulbound");
    }

    function safeTransferFrom(address, address, uint256) external pure {
        revert("NFT: soulbound");
    }

    function safeTransferFrom(address, address, uint256, bytes calldata) external pure {
        revert("NFT: soulbound");
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC165
            || interfaceId == 0x80ac58cd // ERC721
            || interfaceId == 0x5b5e139f; // ERC721Metadata
    }

    function _toString(uint256 value) internal pure returns (string memory) {
        if (value == 0) return "0";
        uint256 tmp = value;
        uint256 digits;
        while (tmp != 0) { digits++; tmp /= 10; }
        bytes memory buf = new bytes(digits);
        while (value != 0) {
            digits--;
            buf[digits] = bytes1(uint8(48 + (value % 10)));
            value /= 10;
        }
        return string(buf);
    }
}
