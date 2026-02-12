// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

interface IChainlinkConsumer {
    function fulfill(bytes32 requestId, uint256 value) external;
}
