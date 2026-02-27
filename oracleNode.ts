import "dotenv/config";
import { ethers } from "ethers";
import { AGGREGATOR_ABI } from "./aggregatorAbi";

// === Status enum must match Solidity ===
// enum Status { NONE, CREATED, COMMIT, REVEAL, FINALIZED, EXPIRED }
const STATUS = {
  NONE: 0,
  CREATED: 1,
  COMMIT: 2,
  REVEAL: 3,
  FINALIZED: 4,
  EXPIRED: 5,
} as const;

type Hex32 = `0x${string}`;

function mustEnv(name: string): string {
  const v = process.env[name];
  if (!v) throw new Error(`Missing env: ${name}`);
  return v;
}

/**
 * TODO: replace with real API call
 * Return an integer value (e.g. price * 1e8)
 */
async function fetchValue(_dataSpec: string, oracleAddress: string): Promise<bigint> {
  // Demo: make each oracle slightly different but deterministic
  // (so you can see aggregation effect)
  const base = 42000_00000000n; // 42000 * 1e8
  const bump = BigInt(parseInt(oracleAddress.slice(2, 6), 16) % 50); // 0..49
  return base + bump;
}

async function waitForRevealPhase(
  agg: ethers.Contract,
  requestId: Hex32,
  maxWaitMs = 120_000,
  pollMs = 1500
): Promise<void> {
  const start = Date.now();
  while (Date.now() - start < maxWaitMs) {
    const s: bigint = await agg.getRequestStatus(requestId);
    const statusNum = Number(s);
    if (statusNum === STATUS.REVEAL) return;
    if (statusNum === STATUS.FINALIZED) throw new Error("Already finalized before reveal");
    if (statusNum === STATUS.EXPIRED) throw new Error("Request expired before reveal");
    await new Promise((r) => setTimeout(r, pollMs));
  }
  throw new Error("Timeout waiting for REVEAL phase");
}

async function main() {
  const RPC_URL = mustEnv("RPC_URL"); // prefer WS if available: wss://...
  const PRIVATE_KEY = mustEnv("PRIVATE_KEY");
  const AGGREGATOR_ADDR = mustEnv("AGGREGATOR_ADDR");

  const provider = RPC_URL.startsWith("ws")
    ? new ethers.WebSocketProvider(RPC_URL)
    : new ethers.JsonRpcProvider(RPC_URL);

  const wallet = new ethers.Wallet(PRIVATE_KEY, provider);
  const oracleAddr = await wallet.getAddress();

  const agg = new ethers.Contract(AGGREGATOR_ADDR, AGGREGATOR_ABI, wallet);

  console.log("Oracle node started");
  console.log("  oracle:", oracleAddr);
  console.log("  aggregator:", AGGREGATOR_ADDR);
  console.log("  rpc:", RPC_URL);

  // prevent double-handing same request
  const seen = new Set<string>();

  agg.on("RequestCreated", async (requestId: Hex32, dataSpec: string, minCommit: number, commitDeadline: bigint, revealDeadline: bigint) => {
    try {
      const key = requestId.toLowerCase();
      if (seen.has(key)) return;
      seen.add(key);

      console.log("\nRequestCreated:", {
        requestId,
        minCommit,
        commitDeadline: commitDeadline.toString(),
        revealDeadline: revealDeadline.toString(),
        dataSpecBytesLen: (dataSpec.length - 2) / 2,
      });

      // 1) fetch value
      const value = await fetchValue(dataSpec, oracleAddr);

      // 2) nonce (bytes32)
      const nonce = ethers.hexlify(ethers.randomBytes(32)) as Hex32;

      // 3) commitment = keccak256(abi.encodePacked(requestId, value, nonce, oracleAddr))
      const commitment = ethers.solidityPackedKeccak256(
        ["bytes32", "uint256", "bytes32", "address"],
        [requestId, value, nonce, oracleAddr]
      ) as Hex32;

      // 4) commit
      console.log("Sending commit...");
      const tx1 = await agg.commit(requestId, commitment);
      console.log("  commit tx:", tx1.hash);
      await tx1.wait();
      console.log("  commit confirmed");

      // 5) wait for REVEAL phase (status==REVEAL)
      console.log("Waiting for REVEAL phase...");
      await waitForRevealPhase(agg, requestId);

      // 6) reveal
      console.log("Sending reveal...", { value: value.toString() });
      const tx2 = await agg.reveal(requestId, value, nonce);
      console.log("  reveal tx:", tx2.hash);
      await tx2.wait();
      console.log("  reveal confirmed");
    } catch (e: any) {
      console.error("Handle request failed:", e?.message ?? e);
    }
  });

  agg.on("Finalized", (requestId: Hex32, aggregatedValue: bigint) => {
    console.log("\nFinalized:", {
      requestId,
      aggregatedValue: aggregatedValue.toString(),
    });
  });

  // keep process alive
  process.on("SIGINT", async () => {
    console.log("Shutting down...");
    try {
      agg.removeAllListeners();
      if (provider instanceof ethers.WebSocketProvider) {
        await provider.destroy();
      }
    } finally {
      process.exit(0);
    }
  });
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
