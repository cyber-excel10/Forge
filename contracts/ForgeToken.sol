// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Votes.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/utils/Nonces.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Strings.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";

contract ForgeToken is ERC20, ERC20Burnable, ERC20Permit, ERC20Votes, AccessControl, Pausable, ReentrancyGuard {
    using Math for uint256;

    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 public constant BURNER_ROLE = keccak256("BURNER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 public constant REWARD_MANAGER_ROLE = keccak256("REWARD_MANAGER_ROLE");

    uint256 public constant MAX_SUPPLY = 1_000_000_000 * 10**18;
    uint256 public constant INITIAL_SUPPLY = 100_000_000 * 10**18;

    uint256 public constant BADGE_MINT_REWARD = 5 * 10**18;
    uint256 public constant LIKE_REWARD = 10 * 10**18;
    uint256 public constant COLLAB_REWARD = 50 * 10**18;
    uint256 public constant EXHIBITION_REWARD = 25 * 10**18;
    uint256 public constant VERIFICATION_REWARD = 20 * 10**18;
    uint256 public constant ORBIT_CONNECT_REWARD = 15 * 10**18;

    uint256 public stakingAPY = 500; // 5%
    uint256 public totalStaked;
    mapping(address => uint256) public stakedBalance;
    mapping(address => uint256) public stakingRewards;
    mapping(address => uint256) public lastRewardClaim;


    uint256 public inflationRate = 200; // 2% initial (200 basis points)
    uint256 public lastInflationAdjustment;
    uint256 public constant INFLATION_ADJUSTMENT_PERIOD = 365 days;

    mapping(string => uint256) public rewardAmounts;
    mapping(address => mapping(string => uint256)) public actionCounts;
    mapping(address => mapping(string => uint256)) public actionTimestamps;
    mapping(address => uint256) public lifetimeRewardsEarned;

    uint256 public constant MINT_FEE = 0.001 ether;
    uint256 public constant COLLABORATION_FEE = 0.005 ether;
    uint256 public treasuryBalance;

    event RewardPaid(address indexed recipient, string action, uint256 amount, uint256 totalEarned);
    event TokensStaked(address indexed user, uint256 amount);
    event TokensUnstaked(address indexed user, uint256 amount);
    event RewardAmountUpdated(string action, uint256 oldAmount, uint256 newAmount);
    event StakingRewardsClaimed(address indexed user, uint256 amount);
    event InflationAdjusted(uint256 newRate, uint256 timestamp);
    event APYUpdated(uint256 oldAPY, uint256 newAPY);

    constructor() ERC20("Forge Token", "FORGE") ERC20Permit("Forge Token") {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(MINTER_ROLE, msg.sender);
        _grantRole(BURNER_ROLE, msg.sender);
        _grantRole(PAUSER_ROLE, msg.sender);
        _grantRole(REWARD_MANAGER_ROLE, msg.sender);

        _mint(msg.sender, INITIAL_SUPPLY);
        _initializeRewards();
        lastInflationAdjustment = block.timestamp;
    }

    function _initializeRewards() internal {
        rewardAmounts["badge_mint"] = BADGE_MINT_REWARD;
        rewardAmounts["like"] = LIKE_REWARD;
        rewardAmounts["collaboration"] = COLLAB_REWARD;
        rewardAmounts["exhibition"] = EXHIBITION_REWARD;
        rewardAmounts["verification"] = VERIFICATION_REWARD;
        rewardAmounts["orbit_connect"] = ORBIT_CONNECT_REWARD;
    }

    function _update(address from, address to, uint256 amount)
        internal
        override(ERC20, ERC20Votes)
    {
        super._update(from, to, amount);
    }

    function nonces(address owner) public view override(ERC20Permit, Nonces) returns (uint256) {
        return super.nonces(owner);
    }

    function _getVotingUnits(address account) 
        internal 
        view 
        override(ERC20Votes)
        returns (uint256) 
    {
        return balanceOf(account);
    }

    function payReward(address to, string memory action)
        external
        onlyRole(REWARD_MANAGER_ROLE)
        nonReentrant
        whenNotPaused
    {
        if (to == address(0)) revert("Invalid address");
        uint256 baseReward = rewardAmounts[action];
        if (baseReward == 0) revert("Invalid action");

        // the rate limit is to claim 1 per day
        string memory key = string(abi.encodePacked(action, "_", uint256(block.timestamp / 86400)));
        if (actionTimestamps[to][key] != 0) revert("Already claimed today");

        // diminishing returns
        uint256 count = actionCounts[to][action];
        uint256 reward = baseReward;
        if (count > 20) reward = (baseReward * 30) / 100;
        else if (count > 10) reward = (baseReward * 50) / 100;
        else if (count > 5) reward = (baseReward * 75) / 100;

        if (totalSupply() + reward > MAX_SUPPLY) revert("Max supply");

        actionCounts[to][action]++;
        actionTimestamps[to][key] = block.timestamp;
        lifetimeRewardsEarned[to] += reward;

        _mint(to, reward);
        emit RewardPaid(to, action, reward, lifetimeRewardsEarned[to]);
    }

    function stakeTokens(uint256 amount) external nonReentrant whenNotPaused {
        if (amount == 0) revert("Zero amount");
        _claimStakingRewards(msg.sender);
        _transfer(msg.sender, address(this), amount);
        stakedBalance[msg.sender] += amount;
        totalStaked += amount;
        emit TokensStaked(msg.sender, amount);
    }

    function unstakeTokens(uint256 amount) external nonReentrant {
        if (amount > stakedBalance[msg.sender]) revert("Insufficient");
        _claimStakingRewards(msg.sender);
        stakedBalance[msg.sender] -= amount;
        totalStaked -= amount;
        _transfer(address(this), msg.sender, amount);
        emit TokensUnstaked(msg.sender, amount);
    }

    function _claimStakingRewards(address user) internal {
        uint256 rewards = getPendingRewards(user);
        if (rewards > 0) {
            _mint(user, rewards);
            stakingRewards[user] += rewards;
            lifetimeRewardsEarned[user] += rewards;
            lastRewardClaim[user] = block.timestamp;
            emit StakingRewardsClaimed(user, rewards);
        }
    }

    function getPendingRewards(address user) public view returns (uint256) {
        return _getPendingRewards(user);
    }

    function _getPendingRewards(address user) internal view returns (uint256) {
        uint256 staked = stakedBalance[user];
        if (staked == 0) return 0;
        uint256 lastClaim = lastRewardClaim[user];
        if (lastClaim == 0) return 0;
        uint256 time = block.timestamp - lastClaim;
        return (staked * stakingAPY * time) / (365 days * 10000);
    }

    function updateRewardAmount(string memory action, uint256 newAmount)
        external
        onlyRole(REWARD_MANAGER_ROLE)
    {
        emit RewardAmountUpdated(action, rewardAmounts[action], newAmount);
        rewardAmounts[action] = newAmount;
    }

    function pause() external onlyRole(PAUSER_ROLE) { _pause(); }
    function unpause() external onlyRole(PAUSER_ROLE) { _unpause(); }

    receive() external payable { treasuryBalance += msg.value; }
}