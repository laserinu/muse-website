// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IStakingERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

/// @title LimStaking — stake LP, earn LIM from an owner-funded pool (TESTNET ONLY)
/// @notice Rewards accrue pro-rata by stake x time at `rewardRate` (LIM/sec total
///         emission). No minting: owner funds the pool via fundRewards(). Claim
///         pays at most the pool balance and keeps any unpaid remainder accrued,
///         so an empty pool never breaks stake/withdraw/claim. This contract
///         must be whitelisted in LinuMuse so reward transfers to users pass.
contract LimStaking {
    address public owner;
    address public immutable stakingToken; // LP token
    address public immutable rewardToken;  // LIM

    uint256 public rewardRate; // reward tokens per second, shared pro-rata
    uint256 public rewardPerTokenStored;
    uint256 public lastUpdateTime;
    uint256 public totalStaked;
    mapping(address => uint256) public stakedOf;
    mapping(address => uint256) public userRewardPerTokenPaid;
    mapping(address => uint256) public rewards; // accrued, unclaimed

    event Staked(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, uint256 amount);
    event RewardClaimed(address indexed user, uint256 amount);
    event RewardsFunded(address indexed funder, uint256 amount);
    event RewardRateSet(uint256 rate);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        require(msg.sender == owner, "Staking: not owner");
        _;
    }
    modifier updateReward(address account) {
        rewardPerTokenStored = rewardPerToken();
        lastUpdateTime = block.timestamp;
        if (account != address(0)) {
            rewards[account] = earned(account);
            userRewardPerTokenPaid[account] = rewardPerTokenStored;
        }
        _;
    }

    constructor(address stakingToken_, address rewardToken_) {
        require(stakingToken_ != address(0) && rewardToken_ != address(0), "Staking: zero addr");
        owner = msg.sender;
        stakingToken = stakingToken_;
        rewardToken = rewardToken_;
        lastUpdateTime = block.timestamp;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Staking: zero owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function rewardPerToken() public view returns (uint256) {
        if (totalStaked == 0) return rewardPerTokenStored;
        return rewardPerTokenStored
            + ((block.timestamp - lastUpdateTime) * rewardRate * 1e18) / totalStaked;
    }

    function earned(address account) public view returns (uint256) {
        return (stakedOf[account] * (rewardPerToken() - userRewardPerTokenPaid[account])) / 1e18
            + rewards[account];
    }

    function balanceOf(address account) external view returns (uint256) { return stakedOf[account]; }
    function rewardPoolBalance() external view returns (uint256) {
        return IStakingERC20(rewardToken).balanceOf(address(this));
    }

    function setRewardRate(uint256 rate) external onlyOwner updateReward(address(0)) {
        rewardRate = rate;
        emit RewardRateSet(rate);
    }

    /// @notice Owner funds the reward pool (approve LIM to this contract first).
    function fundRewards(uint256 amount) external onlyOwner {
        require(amount > 0, "Staking: zero amount");
        _safeTransferFrom(rewardToken, msg.sender, address(this), amount);
        emit RewardsFunded(msg.sender, amount);
    }

    function stake(uint256 amount) external updateReward(msg.sender) {
        require(amount > 0, "Staking: zero amount");
        totalStaked += amount;
        stakedOf[msg.sender] += amount;
        _safeTransferFrom(stakingToken, msg.sender, address(this), amount);
        emit Staked(msg.sender, amount);
    }

    function withdraw(uint256 amount) public updateReward(msg.sender) {
        require(amount > 0, "Staking: zero amount");
        require(stakedOf[msg.sender] >= amount, "Staking: insufficient stake");
        stakedOf[msg.sender] -= amount;
        totalStaked -= amount;
        _safeTransfer(stakingToken, msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Claim accrued rewards, capped at pool balance; remainder stays accrued.
    function claim() public updateReward(msg.sender) returns (uint256 paid) {
        uint256 due = rewards[msg.sender];
        if (due == 0) return 0;
        uint256 pool = IStakingERC20(rewardToken).balanceOf(address(this));
        paid = due < pool ? due : pool;
        if (paid == 0) return 0; // pool empty: keep accrual, do not revert
        rewards[msg.sender] = due - paid;
        _safeTransfer(rewardToken, msg.sender, paid);
        emit RewardClaimed(msg.sender, paid);
    }

    function exit() external {
        uint256 amt = stakedOf[msg.sender];
        if (amt > 0) withdraw(amt);
        claim();
    }

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory d) = token.call(abi.encodeWithSelector(IStakingERC20.transfer.selector, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "Staking: transfer failed");
    }
    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        (bool ok, bytes memory d) = token.call(abi.encodeWithSelector(IStakingERC20.transferFrom.selector, from, to, amount));
        require(ok && (d.length == 0 || abi.decode(d, (bool))), "Staking: transferFrom failed");
    }
}
