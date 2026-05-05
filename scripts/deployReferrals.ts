import { CallData } from "starknet";
import { setup } from "../lib";

const deployer = await setup(process.env.NETWORK);

const [referrals, calls] = await deployer.deferContract(
  "ReferralTagger",
  CallData.compile({}),
);

let response = await deployer.execute([...calls]);
await deployer.waitForTransaction(response.transaction_hash);

console.log("Deployed:", { referrals: referrals.address });
