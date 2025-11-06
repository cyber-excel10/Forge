// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "./interfaces/IForgeToken.sol";

contract ReputationGate is AccessControl, Pausable, ReentrancyGuard {
    IForgeToken public immutable forgeToken;

    struct Reputation {
        uint256 score;
        uint256 level;  
        uint256 reportsReceived;
        uint256 reportsGiven;
        uint256 tokensStaked;
        uint256 badgesMinted;
        uint256 likesReceived;
        uint256 verificationsEarned;
        bool isBanned;
        bool isVerifiedCreator;
        uint256 lastActivityTimestamp;
        uint256 accountAge;
    }

    mapping(address => Reputation) public reputations;
    mapping(address => mapping(address => bool)) public hasReported;
    mapping(address => mapping(address => bool)) public hasTrusted;
    mapping(address => address[]) public trustedBy;
    mapping(address => uint256) public appealTimestamp;

    uint256 public constant INITIAL_REPUTATION = 100;
    uint256 public constant LIKE_REP_BONUS = 5;
    uint256 public constant BADGE_MINT_REP_BONUS = 10;
    uint256 public constant VERIFICATION_REP_BONUS = 25;
    uint256 public constant REPORT_REP_PENALTY = 75;
    uint256 public constant MIN_REP_TO_POST = 50;
    uint256 public constant MIN_REP_TO_REPORT = 100;
    uint256 public constant STAKE_AMOUNT = 100 * 10**18; // 100 FORGE tokn
    uint256 public constant BAN_THRESHOLD = 5;
    uint256 public constant VERIFIED_CREATOR_THRESHOLD = 500;
    uint256 public constant APPEAL_COOLDOWN = 30 days;

    uint256[] public levelThresholds = [
    0,     // Level 1
    100,   // Level 2
    200,   // Level 3
    350,   // Level 4
    500,   // Level 5
    700,   // Level 6
    850,   // Level 7
    950,   // Level 8
    1000   // Level 9
];

    event ReputationInitialized(address indexed user, uint256 score);
    event ReputationUpdated(address indexed user, uint256 oldScore, uint256 newScore, uint256 level);
    event UserReported(address indexed reporter, address indexed reported, string reason);
    event UserBanned(address indexed user, string reason);
    event UserUnbanned(address indexed user);
    event TokensStaked(address indexed user, uint256 amount, uint256 newRepScore);
    event TokensUnstaked(address indexed user, uint256 amount);
    event TrustGiven(address indexed from, address indexed to);
    event TrustRevoked(address indexed from, address indexed to);
    event VerifiedCreatorStatusGranted(address indexed user);
    event AppealSubmitted(address indexed user, uint256 timestamp);

     error InvalidAddress();
    error NotAuthorized();
    error InsufficientReputation();
    error AlreadyReported();
    error CannotReportSelf();
    error UserNotBanned();
    error InsufficientStake();
    error AppealCooldownActive();
    error AlreadyTrusted();

    bytes32 public constant MODERATOR_ROLE = keccak256("MODERATOR_ROLE");

    constructor(address _forgeToken) {
        if (_forgeToken == address(0)) revert InvalidAddress();
        forgeToken = IForgeToken(_forgeToken);
        
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(MODERATOR_ROLE, msg.sender);
    }

     function initializeReputation(address user) external whenNotPaused {
        if (reputations[user].accountAge != 0) return;
        reputations[user] = Reputation({
            score: INITIAL_REPUTATION,
            level: 1,
            reportsReceived: 0,
            reportsGiven: 0,
            tokensStaked: 0,
            badgesMinted: 0,
            likesReceived: 0,
            verificationsEarned: 0,
            isBanned: false,
            isVerifiedCreator: false,
            lastActivityTimestamp: block.timestamp,
            accountAge: block.timestamp
        });
        
        emit ReputationInitialized(user, INITIAL_REPUTATION);
    }

    function increaseReputation(address user, string memory action, uint256 customAmount) 
        external 
        onlyRole(MODERATOR_ROLE) 
        whenNotPaused 
    {
        if (reputations[user].accountAge == 0) {
            this.initializeReputation(user);
        }
        
        uint256 amount = customAmount;
        if (customAmount == 0) {
            // Use predefined amounts based on action
            bytes32 actionHash = keccak256(bytes(action));
            if (actionHash == keccak256("like")) amount = LIKE_REP_BONUS;
            else if (actionHash == keccak256("badge_mint")) amount = BADGE_MINT_REP_BONUS;
            else if (actionHash == keccak256("verification")) amount = VERIFICATION_REP_BONUS;
        }
        
        uint256 oldScore = reputations[user].score;
        uint256 newScore = oldScore + amount;
        if (newScore > 1000) newScore = 1000; // Cap at 1000
        
        reputations[user].score = newScore;
        reputations[user].lastActivityTimestamp = block.timestamp;
        
        // Update level
        uint256 newLevel = _calculateLevel(newScore);
        reputations[user].level = newLevel;
        
        // Grant verified creator status
        if (newScore >= VERIFIED_CREATOR_THRESHOLD && !reputations[user].isVerifiedCreator) {
            reputations[user].isVerifiedCreator = true;
            emit VerifiedCreatorStatusGranted(user);
        }
        
        emit ReputationUpdated(user, oldScore, newScore, newLevel);
    }

    // @notice Report user for misconduct
    function reportUser(address reported, string memory reason) 
        external 
        nonReentrant 
        whenNotPaused 
    {
        if (msg.sender == reported) revert CannotReportSelf();
        if (hasReported[msg.sender][reported]) revert AlreadyReported();
        if (reputations[msg.sender].score < MIN_REP_TO_REPORT) {
            revert InsufficientReputation();
        }
        
        hasReported[msg.sender][reported] = true;
        reputations[reported].reportsReceived++;
        reputations[msg.sender].reportsGiven++;
        
        uint256 oldScore = reputations[reported].score;
        uint256 penalty = REPORT_REP_PENALTY;
        
        // Scale penalty based on reporter's reputation
        if (reputations[msg.sender].isVerifiedCreator) {
            penalty = penalty * 150 / 100; // 50 percent more impact from verified creators
        }
        
        uint256 newScore = oldScore > penalty ? oldScore - penalty : 0;
        reputations[reported].score = newScore;
        reputations[reported].level = _calculateLevel(newScore);
        
        emit UserReported(msg.sender, reported, reason);
        emit ReputationUpdated(reported, oldScore, newScore, reputations[reported].level);
        
        // Auto ban if threshold reached
        if (reputations[reported].reportsReceived >= BAN_THRESHOLD && !reputations[reported].isBanned) {
            reputations[reported].isBanned = true;
            reputations[reported].score = 0;
            reputations[reported].level = 0;
            emit UserBanned(reported, "Exceeded report threshold");
        }
    }

    // @notice Stake tokens to boost reputation
    function stakeTokens(uint256 amount) 
        external 
        nonReentrant 
        whenNotPaused 
    {
        if (amount < STAKE_AMOUNT) revert InsufficientStake();
        if (forgeToken.balanceOf(msg.sender) < amount) revert InsufficientStake();
        
        require(
            forgeToken.transferFrom(msg.sender, address(this), amount),
            "Transfer failed"
        );
        
        if (reputations[msg.sender].accountAge == 0) {
            this.initializeReputation(msg.sender);
        }
        
        reputations[msg.sender].tokensStaked += amount;
        
        // Boost reputation based on stake
        uint256 repBoost = (amount / STAKE_AMOUNT) * 50; // 50 rep per 100 FORGE
        uint256 oldScore = reputations[msg.sender].score;
        uint256 newScore = oldScore + repBoost;
        if (newScore > 1000) newScore = 1000;
        
        reputations[msg.sender].score = newScore;
        reputations[msg.sender].level = _calculateLevel(newScore);
        
        emit TokensStaked(msg.sender, amount, newScore);
        emit ReputationUpdated(msg.sender, oldScore, newScore, reputations[msg.sender].level);
    }

    // @notice Unstake tokens with penalty if banned
    function unstakeTokens(uint256 amount) 
        external 
        nonReentrant 
    {
        if (reputations[msg.sender].tokensStaked < amount) revert InsufficientStake();
        
        reputations[msg.sender].tokensStaked -= amount;
        
        // 50 percentage penalty if banned
        uint256 transferAmount = reputations[msg.sender].isBanned ? amount / 2 : amount;
        
        // @notice User must approve this contract to transfer FORGE tokens

    require(
    forgeToken.transferFrom(msg.sender, address(this), amount),
    "Transfer failed"
    );
        emit TokensUnstaked(msg.sender, transferAmount);
    }

    // @notice Give trust to another user
    function trustUser(address user) external whenNotPaused {
        if (user == msg.sender) revert CannotReportSelf();
        if (hasTrusted[msg.sender][user]) revert AlreadyTrusted();
        if (reputations[msg.sender].score < MIN_REP_TO_POST) {
            revert InsufficientReputation();
        }
        
        hasTrusted[msg.sender][user] = true;
        trustedBy[user].push(msg.sender);
        
        // small reputation boost
        uint256 oldScore = reputations[user].score;
        uint256 newScore = oldScore + 5;
        if (newScore > 1000) newScore = 1000;
        
        reputations[user].score = newScore;
        reputations[user].level = _calculateLevel(newScore);
        
        emit TrustGiven(msg.sender, user);
        emit ReputationUpdated(user, oldScore, newScore, reputations[user].level);
    }

    // @notice Submission of  appeal to be unbanned
    function submitAppeal() external {
        if (!reputations[msg.sender].isBanned) revert UserNotBanned();
        if (block.timestamp < appealTimestamp[msg.sender] + APPEAL_COOLDOWN) {
            revert AppealCooldownActive();
        }
        
        appealTimestamp[msg.sender] = block.timestamp;
        emit AppealSubmitted(msg.sender, block.timestamp);
    }

    // @notice Moderator helps realse banned user
    function unbanUser(address user) 
        external 
        onlyRole(MODERATOR_ROLE) 
    {
        if (!reputations[user].isBanned) revert UserNotBanned();
        
        reputations[user].isBanned = false;
        reputations[user].score = INITIAL_REPUTATION / 2; 
        reputations[user].level = _calculateLevel(reputations[user].score);
        reputations[user].reportsReceived = 0;
        
        emit UserUnbanned(user);
    }

    // @notice Check if user can perform action
    function canPost(address user) external view returns (bool) {
        return reputations[user].score >= MIN_REP_TO_POST && 
               !reputations[user].isBanned;
    }

    // @notice Check if user can report others
    function canReport(address user) external view returns (bool) {
        return reputations[user].score >= MIN_REP_TO_REPORT &&
               !reputations[user].isBanned;
    }

    // @notice Get full reputation data
    function getReputation(address user) 
        external 
        view 
        returns (Reputation memory) 
    {
        return reputations[user];
    }

    // @notice Get users who trust this user
    function getTrustedBy(address user) 
        external 
        view 
        returns (address[] memory) 
    {
        return trustedBy[user];
    }

    // @notice Calculate level from score
    function _calculateLevel(uint256 score) internal view returns (uint256) {
        for (uint256 i = levelThresholds.length - 1; i > 0; i--) {
            if (score >= levelThresholds[i]) {
                return i + 1;
            }
        }
        return 1;
    }

    function pause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }
}