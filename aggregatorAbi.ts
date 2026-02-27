export const AGGREGATOR_ABI = [
  // event RequestCreated(bytes32 requestId, bytes dataSpec, uint16 minCommit, uint64 commitDeadline, uint64 revealDeadline)
  "event RequestCreated(bytes32 indexed requestId, bytes dataSpec, uint16 minCommit, uint64 commitDeadline, uint64 revealDeadline)",

  // event Finalized(bytes32 requestId, uint256 aggregatedValue)
  "event Finalized(bytes32 indexed requestId, uint256 aggregatedValue)",

  // functions we need
  "function commit(bytes32 requestId, bytes32 commitment) external",
  "function reveal(bytes32 requestId, uint256 value, bytes32 nonce) external",
  "function getRequestStatus(bytes32 requestId) external view returns (uint8)",
];
