// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/utils/Counters.sol";
import "./interfaces/IForgeToken.sol";
import "./interfaces/ISkillBadge.sol";

contract ImpactChain is AccessControl, ReentrancyGuard, Pausable {
    using Counters for Counters.Counter;
    Counters.Counter private _collabIds;
    
    IForgeToken public immutable forgeToken;
    ISkillBadge public immutable skillBadge;

    struct Collaboration {
        uint256 id;
        address[] creators;
        uint256[] badgeIds;
        uint256[] shares;
        uint256 totalSales;
        uint256 priceInEth;
        uint256 priceInForge;
        bool isActive;
        string collabURI;
        string title;
        string description;
        uint256 createdAt;
        uint256 royaltyPercentage;
        bool allowResale;
    }

    struct Sale {
        uint256 collabId;
        address buyer;
        uint256 pricePaid;
        uint256 timestamp;
        bool paidInForge;
    }
    
    mapping(uint256 => Collaboration) public collaborations;
    mapping(uint256 => mapping(address => uint256)) public earnings;
    mapping(uint256 => Sale[]) public salesHistory;
    mapping(address => uint256[]) public userCollaborations;
    mapping(uint256 => mapping(address => bool)) public hasPurchased;
    
    uint256 public platformFeePercentage = 250; // 2.5%
    uint256 public treasuryBalance;
    
    event CollaborationCreated(uint256 indexed collabId, address[] creators, uint256[] badgeIds, uint256 priceInEth, uint256 priceInForge);
    event CollaborationSold(uint256 indexed collabId, address indexed buyer, uint256 price, bool paidInForge);
    event RoyaltiesClaimed(uint256 indexed collabId, address indexed creator, uint256 amount);
    event CollaborationDeactivated(uint256 indexed collabId);
    event PlatformFeeUpdated(uint256 oldFee, uint256 newFee);
    
    error InvalidCollaboration();
    error NotCollaborator();
    error InsufficientPayment();
    error AlreadyPurchased();
    error NotActive();
    error NoEarningsToClaim();
    error InvalidShares();
    error InvalidPrice();

    bytes32 public constant MODERATOR_ROLE = keccak256("MODERATOR_ROLE");

    constructor(address _forgeToken, address _skillBadge) {
        if (_forgeToken == address(0) || _skillBadge == address(0)) revert InvalidCollaboration();
        forgeToken = IForgeToken(_forgeToken);
        skillBadge = ISkillBadge(_skillBadge);
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(MODERATOR_ROLE, msg.sender);
    }

    function createCollaboration(
        address[] memory creators,
        uint256[] memory badgeIds,
        uint256[] memory shares,
        uint256 priceInEth,
        uint256 priceInForge,
        string memory collabURI,
        string memory title,
        string memory description,
        uint256 royaltyPercentage,
        bool allowResale
    ) external nonReentrant whenNotPaused returns (uint256) {
        if (creators.length < 2) revert InvalidCollaboration();
        if (creators.length != badgeIds.length || creators.length != shares.length) revert InvalidCollaboration();
        if (priceInEth == 0 && priceInForge == 0) revert InvalidPrice();
        if (royaltyPercentage > 5000) revert InvalidShares();

        uint256 totalShares = 0;
        for (uint256 i = 0; i < shares.length; i++) {
            totalShares += shares[i];
            if (skillBadge.ownerOf(badgeIds[i]) != creators[i]) revert NotCollaborator();
        }
        if (totalShares != 100) revert InvalidShares();

        _collabIds.increment();
        uint256 newCollabId = _collabIds.current();

        collaborations[newCollabId] = Collaboration({
            id: newCollabId,
            creators: creators,
            badgeIds: badgeIds,
            shares: shares,
            totalSales: 0,
            priceInEth: priceInEth,
            priceInForge: priceInForge,
            isActive: true,
            collabURI: collabURI,
            title: title,
            description: description,
            createdAt: block.timestamp,
            royaltyPercentage: royaltyPercentage,
            allowResale: allowResale
        });

        for (uint256 i = 0; i < creators.length; i++) {
            userCollaborations[creators[i]].push(newCollabId);
            forgeToken.payReward(creators[i], "collaboration");
        }

        emit CollaborationCreated(newCollabId, creators, badgeIds, priceInEth, priceInForge);
        return newCollabId;
    }

    function purchaseCollaborationETH(uint256 collabId) external payable nonReentrant whenNotPaused {
        Collaboration storage collab = collaborations[collabId];
        if (!collab.isActive) revert NotActive();
        if (msg.value < collab.priceInEth) revert InsufficientPayment();
        if (hasPurchased[collabId][msg.sender]) revert AlreadyPurchased();

        hasPurchased[collabId][msg.sender] = true;
        collab.totalSales++;

        uint256 platformFee = (msg.value * platformFeePercentage) / 10000;
        uint256 remaining = msg.value - platformFee;
        treasuryBalance += platformFee;

        for (uint256 i = 0; i < collab.creators.length; i++) {
            uint256 share = (remaining * collab.shares[i]) / 100;
            earnings[collabId][collab.creators[i]] += share;
        }

        salesHistory[collabId].push(Sale(collabId, msg.sender, msg.value, block.timestamp, false));
        emit CollaborationSold(collabId, msg.sender, msg.value, false);
    }

    function purchaseCollaborationForge(uint256 collabId) external nonReentrant whenNotPaused {
        Collaboration storage collab = collaborations[collabId];
        if (!collab.isActive) revert NotActive();
        if (collab.priceInForge == 0) revert InvalidPrice();
        if (hasPurchased[collabId][msg.sender]) revert AlreadyPurchased();

        uint256 price = collab.priceInForge;
        require(forgeToken.transferFrom(msg.sender, address(this), price), "Transfer failed");

        hasPurchased[collabId][msg.sender] = true;
        collab.totalSales++;

        uint256 platformFee = (price * platformFeePercentage) / 10000;
        uint256 remaining = price - platformFee;

        for (uint256 i = 0; i < collab.creators.length; i++) {
            uint256 share = (remaining * collab.shares[i]) / 100;
            earnings[collabId][collab.creators[i]] += share;
        }

        salesHistory[collabId].push(Sale(collabId, msg.sender, price, block.timestamp, true));
        emit CollaborationSold(collabId, msg.sender, price, true);
    }

    function claimRoyalties(uint256 collabId) external nonReentrant {
        uint256 amount = earnings[collabId][msg.sender];
        if (amount == 0) revert NoEarningsToClaim();
        earnings[collabId][msg.sender] = 0;

        bool paidInForge = salesHistory[collabId].length > 0 && salesHistory[collabId][0].paidInForge;

        if (paidInForge) {
            require(forgeToken.transfer(msg.sender, amount), "Transfer failed");
        } else {
            (bool s, ) = payable(msg.sender).call{value: amount}("");
            require(s, "Transfer failed");
        }

        emit RoyaltiesClaimed(collabId, msg.sender, amount);
    }
    // @notice Deactivate collaboration
    function deactivateCollaboration(uint256 collabId) external {
        Collaboration storage collab = collaborations[collabId];
        
        // Only collaborators can deactivate
        bool isCollaborator = false;
        for (uint256 i = 0; i < collab.creators.length; i++) {
            if (collab.creators[i] == msg.sender) {
                isCollaborator = true;
                break;
            }
        }
        if (!isCollaborator) revert NotCollaborator();
        
        collab.isActive = false;
        emit CollaborationDeactivated(collabId);
    }

    // @notice Get collaboration details
    function getCollaboration(uint256 collabId) 
        external 
        view 
        returns (Collaboration memory) 
    {
        return collaborations[collabId];
    }

    // @notice Get user's collaborations
    function getUserCollaborations(address user) 
        external 
        view 
        returns (uint256[] memory) 
    {
        return userCollaborations[user];
    }

    /// @notice Get sales history for collaboration
    function getSalesHistory(uint256 collabId) 
        external 
        view 
        returns (Sale[] memory) 
    {
        return salesHistory[collabId];
    }

    // @notice Get earnings for creator in specific collaboration
    function getEarnings(uint256 collabId, address creator) 
        external 
        view 
        returns (uint256) 
    {
        return earnings[collabId][creator];
    }

    // @notice Update platform fee
    function updatePlatformFee(uint256 newFee) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        if (newFee > 1000) revert InvalidShares(); // Maximum 10%
        uint256 oldFee = platformFeePercentage;
        platformFeePercentage = newFee;
        emit PlatformFeeUpdated(oldFee, newFee);
    }

    // @notice Withdraw platform treasury
    function withdrawTreasury(address payable to) 
        external 
        onlyRole(DEFAULT_ADMIN_ROLE) 
    {
        uint256 amount = treasuryBalance;
        treasuryBalance = 0;
        (bool success, ) = to.call{value: amount}("");
        require(success, "Transfer failed");
    }

    function pause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    receive() external payable {}

}