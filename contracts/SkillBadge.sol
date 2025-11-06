// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Counters.sol";
import "./interfaces/IForgeToken.sol";

contract SkillBadge is ERC721URIStorage, AccessControl, Pausable, ReentrancyGuard {
    using Counters for Counters.Counter;
    Counters.Counter private _tokenIds;
    
    IForgeToken public immutable forgeToken;

    struct Badge {
        string mediaURI;
        string metadataURI;
        string category;
        uint256 likes;
        uint256 level;
        uint256 timestamp;
        address creator;
        bool isExhibition;
        bool isVerified;
        uint256 views;
        uint256 shares;
        string[] tags;
    }

    mapping(uint256 => Badge) public badges;
    mapping(uint256 => mapping(address => bool)) public hasLiked;
    mapping(uint256 => mapping(address => bool)) public hasViewed;
    mapping(address => uint256[]) public userBadges;
    mapping(string => uint256[]) public categoryBadges;
    mapping(address => bool) public isBlacklisted;

    uint256 public mintFee = 0.001 ether;
    uint256 public constant EVOLUTION_THRESHOLD = 50;
    uint256 public constant MAX_LEVEL = 10;
    uint256 public treasuryBalance;

    event BadgeMinted(uint256 indexed tokenId, address indexed creator, string category, bool isExhibition);
    event BadgeLiked(uint256 indexed tokenId, address indexed liker, uint256 newLikeCount);
    event BadgeEvolved(uint256 indexed tokenId, uint256 newLevel);
    event BadgeVerified(uint256 indexed tokenId, address indexed verifier);
    event BadgeViewed(uint256 indexed tokenId, address indexed viewer);
    event BadgeShared(uint256 indexed tokenId, address indexed sharer);
    event ExhibitionCreated(uint256 indexed tokenId, address indexed creator, string category);
    event UserBlacklisted(address indexed user, string reason);
    event UserWhitelisted(address indexed user);
    event MintFeeUpdated(uint256 oldFee, uint256 newFee);

    error BadgeNotExists();
    error NotAuthorized();
    error BlacklistedUser();
    error AlreadyLiked();
    error MaxLevelReached();
    error InvalidMetadata();
    error InsufficientFee();

    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 public constant VERIFIER_ROLE = keccak256("VERIFIER_ROLE");

    constructor(address _forgeToken) ERC721("SkillForge Badge", "SKILL") {
        if (_forgeToken == address(0)) revert InvalidMetadata();
        forgeToken = IForgeToken(_forgeToken);

        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(MINTER_ROLE, msg.sender);
        _grantRole(VERIFIER_ROLE, msg.sender);
    }

    // badge miniting
    function mintBadge(
        string memory mediaURI,
        string memory metadataURI,
        string memory category,
        bool isExhibition,
        string[] memory tags
    ) external payable nonReentrant whenNotPaused returns (uint256) {
        if (isBlacklisted[msg.sender]) revert BlacklistedUser();
        if (msg.value < mintFee) revert InsufficientFee();
        if (bytes(mediaURI).length == 0 || bytes(category).length == 0) revert InvalidMetadata();

        _tokenIds.increment();
        uint256 newTokenId = _tokenIds.current();

        _safeMint(msg.sender, newTokenId);
        _setTokenURI(newTokenId, metadataURI);

        badges[newTokenId] = Badge({
            mediaURI: mediaURI,
            metadataURI: metadataURI,
            category: category,
            likes: 0,
            level: 1,
            timestamp: block.timestamp,
            creator: msg.sender,
            isExhibition: isExhibition,
            isVerified: false,
            views: 0,
            shares: 0,
            tags: tags
        });

        userBadges[msg.sender].push(newTokenId);
        categoryBadges[category].push(newTokenId);
        treasuryBalance += msg.value;

        if (isExhibition) {
            emit ExhibitionCreated(newTokenId, msg.sender, category);
            forgeToken.payReward(msg.sender, "exhibition");
        } else {
            forgeToken.payReward(msg.sender, "badge_mint");
        }

        emit BadgeMinted(newTokenId, msg.sender, category, isExhibition);
        return newTokenId;
    }

    function likeBadge(uint256 tokenId) external nonReentrant whenNotPaused {
        if (!_exists(tokenId)) revert BadgeNotExists();
        if (hasLiked[tokenId][msg.sender]) revert AlreadyLiked();
        if (ownerOf(tokenId) == msg.sender) revert NotAuthorized();
        if (isBlacklisted[msg.sender]) revert BlacklistedUser();

        hasLiked[tokenId][msg.sender] = true;
        badges[tokenId].likes++;

        address badgeOwner = ownerOf(tokenId);
        forgeToken.payReward(badgeOwner, "like");

        uint256 currentLevel = badges[tokenId].level;
        if (badges[tokenId].likes >= currentLevel * EVOLUTION_THRESHOLD && currentLevel < MAX_LEVEL) {
            badges[tokenId].level++;
            emit BadgeEvolved(tokenId, badges[tokenId].level);
        }

        emit BadgeLiked(tokenId, msg.sender, badges[tokenId].likes);
    }

    // view  or share.
    function viewBadge(uint256 tokenId) external {
        if (!_exists(tokenId)) revert BadgeNotExists();
        if (!hasViewed[tokenId][msg.sender]) {
            hasViewed[tokenId][msg.sender] = true;
            badges[tokenId].views++;
            emit BadgeViewed(tokenId, msg.sender);
        }
    }

    function shareBadge(uint256 tokenId) external {
        if (!_exists(tokenId)) revert BadgeNotExists();
        badges[tokenId].shares++;
        emit BadgeShared(tokenId, msg.sender);
    }

    //  verification 
    function verifyBadge(uint256 tokenId) external onlyRole(VERIFIER_ROLE) {
        if (!_exists(tokenId)) revert BadgeNotExists();
        badges[tokenId].isVerified = true;
        forgeToken.payReward(ownerOf(tokenId), "verification");
        emit BadgeVerified(tokenId, msg.sender);
    }

    function getBadge(uint256 tokenId) external view returns (Badge memory) {
        if (!_exists(tokenId)) revert BadgeNotExists();
        return badges[tokenId];
    }

    function getUserBadges(address user) external view returns (uint256[] memory) {
        return userBadges[user];
    }

    function getBadgesByCategory(string memory category) external view returns (uint256[] memory) {
        return categoryBadges[category];
    }

    function getTotalBadges() external view returns (uint256) {
        return _tokenIds.current();
    }

    function updateMintFee(uint256 newFee) external onlyRole(DEFAULT_ADMIN_ROLE) {
        emit MintFeeUpdated(mintFee, newFee);
        mintFee = newFee;
    }

    function blacklistUser(address user, string memory reason) external onlyRole(DEFAULT_ADMIN_ROLE) {
        isBlacklisted[user] = true;
        emit UserBlacklisted(user, reason);
    }

    function whitelistUser(address user) external onlyRole(DEFAULT_ADMIN_ROLE) {
        isBlacklisted[user] = false;
        emit UserWhitelisted(user);
    }

    function withdrawTreasury(address payable to) external onlyRole(DEFAULT_ADMIN_ROLE) {
        uint256 amount = treasuryBalance;
        treasuryBalance = 0;
        (bool success, ) = to.call{value: amount}("");
        require(success, "Transfer failed");
    }

    function pause() external onlyRole(DEFAULT_ADMIN_ROLE) { _pause(); }
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) { _unpause(); }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC721URIStorage, AccessControl)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }

    function _exists(uint256 tokenId) internal view returns (bool) {
        return _ownerOf(tokenId) != address(0);
    }
}