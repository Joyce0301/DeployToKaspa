// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

interface IAggregator {
    function createRequest(
        bytes32 requestId,
        bytes calldata dataSpec,
        uint16 minCommit,
        uint64 commitDeadline,
        uint64 revealDeadline
    ) external;

    function getRequestStatus(bytes32 requestId) external view returns (uint8);
}

interface IChainlinkConsumer {
    function fulfill(bytes32 requestId, uint256 value) external;
}


contract ChainlinkCoordinator {
    address public owner;
    address public aggregator;

    event RequestSubmitted(bytes32 indexed requestId, address indexed consumer, bytes dataSpec);
    event RequestFulfilled(bytes32 indexed requestId, address indexed consumer, uint256 value);

    struct RequestMeta {
        address consumer;
        bool fulfilled;
    }

    mapping(bytes32 => RequestMeta) public requests;
    uint256 public nonce;

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    modifier onlyAggregator() {
        require(msg.sender == aggregator, "not aggregator");
        _;
    }

    constructor(address _aggregator) {
        owner = msg.sender;
        aggregator = _aggregator;
    }

    function setAggregator(address _aggregator) external onlyOwner {
        aggregator = _aggregator;
    }

    /// @notice consumer 调用：创建请求
    function requestData(
        bytes calldata dataSpec,
        uint16 minCommit,
        uint32 commitWindowBlocks,
        uint32 revealWindowBlocks
    ) external returns (bytes32 requestId) {
        // 生成 requestId（简单可用：consumer + nonce + blockhash）
        nonce++;
        requestId = keccak256(abi.encodePacked(msg.sender, nonce, block.chainid, block.number));

        require(requests[requestId].consumer == address(0), "requestId exists");
        requests[requestId] = RequestMeta({consumer: msg.sender, fulfilled: false});

        uint64 commitDeadline = uint64(block.number + commitWindowBlocks);
        uint64 revealDeadline = uint64(commitDeadline + revealWindowBlocks);

        IAggregator(aggregator).createRequest(
            requestId,
            dataSpec,
            minCommit,
            commitDeadline,
            revealDeadline
        );

        emit RequestSubmitted(requestId, msg.sender, dataSpec);
    }

    /// @notice 聚合合约回调：上报最终结果，然后由 Coordinator 回调 consumer
    function reportFinal(bytes32 requestId, uint256 value) external onlyAggregator {
        RequestMeta storage rm = requests[requestId];
        require(rm.consumer != address(0), "unknown request");
        require(!rm.fulfilled, "already fulfilled");

        rm.fulfilled = true;

        IChainlinkConsumer(rm.consumer).fulfill(requestId, value);
        emit RequestFulfilled(requestId, rm.consumer, value);
    }
}
