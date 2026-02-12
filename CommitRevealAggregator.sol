// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

interface ICoordinator {
    function reportFinal(bytes32 requestId, uint256 value) external;
}

contract CommitRevealAggregator {
    enum Status { NONE, CREATED, COMMIT, REVEAL, FINALIZED, EXPIRED }

    address public owner;
    address public coordinator;

    // MVP：白名单 oracle
    mapping(address => bool) public isOracle;

    event OracleSet(address indexed oracle, bool allowed);

    event RequestCreated(
        bytes32 indexed requestId,
        bytes dataSpec,
        uint16 minCommit,
        uint64 commitDeadline,
        uint64 revealDeadline
    );
    event Committed(bytes32 indexed requestId, address indexed oracle, bytes32 commitment);
    event Revealed(bytes32 indexed requestId, address indexed oracle, uint256 value);
    event Finalized(bytes32 indexed requestId, uint256 aggregatedValue);
    event Expired(bytes32 indexed requestId);

    struct Request {
        Status status;
        bytes dataSpec;

        uint16 minCommit;
        uint64 commitDeadline;
        uint64 revealDeadline;

        uint16 commitCount;
        uint16 revealCount;

        uint256 sum; // MVP：用平均数（sum / revealCount）
        mapping(address => bytes32) commitOf;
        mapping(address => bool) revealed;
    }

    mapping(bytes32 => Request) private req;

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    modifier onlyCoordinator() {
        require(msg.sender == coordinator, "not coordinator");
        _;
    }

    modifier onlyOracle() {
        require(isOracle[msg.sender], "not oracle");
        _;
    }

    constructor(address _coordinator) {
        owner = msg.sender;
        coordinator = _coordinator;
    }

    function setCoordinator(address _coordinator) external onlyOwner {
        coordinator = _coordinator;
    }

    function setOracle(address oracle, bool allowed) external onlyOwner {
        isOracle[oracle] = allowed;
        emit OracleSet(oracle, allowed);
    }

    function getRequestStatus(bytes32 requestId) external view returns (uint8) {
        return uint8(req[requestId].status);
    }

    function createRequest(
        bytes32 requestId,
        bytes calldata dataSpec,
        uint16 minCommit,
        uint64 commitDeadline,
        uint64 revealDeadline
    ) external onlyCoordinator {
        Request storage r = req[requestId];
        require(r.status == Status.NONE, "exists");
        require(minCommit > 0, "minCommit=0");
        require(commitDeadline < revealDeadline, "bad deadlines");

        r.status = Status.CREATED;
        r.dataSpec = dataSpec;
        r.minCommit = minCommit;
        r.commitDeadline = commitDeadline;
        r.revealDeadline = revealDeadline;

        // 创建后直接进入 COMMIT 阶段
        r.status = Status.COMMIT;

        emit RequestCreated(requestId, dataSpec, minCommit, commitDeadline, revealDeadline);
    }

    /// @notice commitment = keccak256(abi.encodePacked(requestId, value, nonce, oracleAddr))
    function commit(bytes32 requestId, bytes32 commitment) external onlyOracle {
        Request storage r = req[requestId];
        _refreshStatus(r, requestId);

        require(r.status == Status.COMMIT, "not commit phase");
        require(block.number <= r.commitDeadline, "commit closed");
        require(r.commitOf[msg.sender] == bytes32(0), "already committed");

        r.commitOf[msg.sender] = commitment;
        r.commitCount += 1;

        emit Committed(requestId, msg.sender, commitment);

        // 达到 minCommit 后，允许进入 REVEAL（也可以等到 commitDeadline 再切）
        if (r.commitCount >= r.minCommit) {
            r.status = Status.REVEAL;
        }
    }

    function reveal(bytes32 requestId, uint256 value, bytes32 nonce) external onlyOracle {
        Request storage r = req[requestId];
        _refreshStatus(r, requestId);

        require(r.status == Status.REVEAL, "not reveal phase");
        require(block.number <= r.revealDeadline, "reveal closed");

        bytes32 committed = r.commitOf[msg.sender];
        require(committed != bytes32(0), "no commit");
        require(!r.revealed[msg.sender], "already revealed");

        bytes32 expectHash = keccak256(abi.encodePacked(requestId, value, nonce, msg.sender));
        require(expectHash == committed, "bad reveal");

        r.revealed[msg.sender] = true;
        r.revealCount += 1;
        r.sum += value;

        emit Revealed(requestId, msg.sender, value);

        // MVP：revealed >= minCommit 就 finalize（也可用更严格条件：revealed == commitCount 或到期 finalize）
        if (r.revealCount >= r.minCommit) {
            _finalize(requestId, r);
        }
    }

    /// @notice 允许任何人触发：如果到期了就 finalize/expire
    function poke(bytes32 requestId) external {
        Request storage r = req[requestId];
        _refreshStatus(r, requestId);

        if (r.status == Status.REVEAL && block.number > r.revealDeadline) {
            // 到期：如果有足够 reveal 就 finalize，否则 expire
            if (r.revealCount >= r.minCommit) {
                _finalize(requestId, r);
            } else {
                r.status = Status.EXPIRED;
                emit Expired(requestId);
            }
        }

        if (r.status == Status.COMMIT && block.number > r.commitDeadline) {
            // commit 到期：如果 commit 不够直接 expire
            if (r.commitCount < r.minCommit) {
                r.status = Status.EXPIRED;
                emit Expired(requestId);
            } else {
                // commit 够：进入 reveal
                r.status = Status.REVEAL;
            }
        }
    }

    function _finalize(bytes32 requestId, Request storage r) internal {
        require(r.status == Status.REVEAL, "bad status");
        require(r.revealCount > 0, "no reveal");

        uint256 avg = r.sum / uint256(r.revealCount);
        r.status = Status.FINALIZED;

        emit Finalized(requestId, avg);

        // 回调 Coordinator → Consumer
        ICoordinator(coordinator).reportFinal(requestId, avg);
    }

    function _refreshStatus(Request storage r, bytes32 requestId) internal {
        if (r.status == Status.COMMIT && block.number > r.commitDeadline) {
            if (r.commitCount < r.minCommit) {
                r.status = Status.EXPIRED;
                emit Expired(requestId);
            } else {
                r.status = Status.REVEAL;
            }
        }

        if (r.status == Status.REVEAL && block.number > r.revealDeadline) {
            if (r.revealCount < r.minCommit) {
                r.status = Status.EXPIRED;
                emit Expired(requestId);
            }
            // 注意：到期 finalize 由 poke() 做（避免在用户 reveal/commit 中自动 finalize 引发复杂边界）
        }
    }
}
