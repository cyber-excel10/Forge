// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IForgeToken {
    function payReward(address to, string memory action) external;
    function mintFee() external view returns (uint256);
    function collaborationFee() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}