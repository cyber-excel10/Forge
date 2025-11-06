// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface ISkillBadge {
    function ownerOf(uint256 tokenId) external view returns (address);
    
    function getBadge(uint256 tokenId) external view returns (
        string memory mediaURI,
        string memory metadataURI,
        string memory category,
        uint256 likes,
        uint256 level,
        uint256 timestamp,
        address creator,
        bool isExhibition,
        bool isVerified,
        uint256 views,
        uint256 shares,
        string[] memory tags
    );
}