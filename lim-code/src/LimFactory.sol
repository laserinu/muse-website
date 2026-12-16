// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "./LimPair.sol";

/// @title LimFactory — V2 pair factory (TESTNET ONLY)
contract LimFactory {
    address public feeTo;
    address public feeToSetter;
    mapping(address => mapping(address => address)) public getPair;
    address[] public allPairs;

    event PairCreated(address indexed token0, address indexed token1, address pair, uint256 pairIndex);

    constructor(address feeToSetter_) {
        require(feeToSetter_ != address(0), "LimFactory: zero setter");
        feeToSetter = feeToSetter_;
    }

    function allPairsLength() external view returns (uint256) { return allPairs.length; }

    function createPair(address tokenA, address tokenB) external returns (address pair) {
        require(tokenA != tokenB, "LimFactory: IDENTICAL_ADDRESSES");
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), "LimFactory: ZERO_ADDRESS");
        require(getPair[token0][token1] == address(0), "LimFactory: PAIR_EXISTS");
        bytes32 salt = keccak256(abi.encodePacked(token0, token1));
        pair = address(new LimPair{salt: salt}());
        LimPair(pair).initialize(token0, token1);
        getPair[token0][token1] = pair;
        getPair[token1][token0] = pair;
        allPairs.push(pair);
        emit PairCreated(token0, token1, pair, allPairs.length);
    }

    function setFeeTo(address feeTo_) external {
        require(msg.sender == feeToSetter, "LimFactory: FORBIDDEN");
        feeTo = feeTo_;
    }

    function setFeeToSetter(address feeToSetter_) external {
        require(msg.sender == feeToSetter, "LimFactory: FORBIDDEN");
        require(feeToSetter_ != address(0), "LimFactory: zero setter");
        feeToSetter = feeToSetter_;
    }
}
