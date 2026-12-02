# Lacuna protocol

Privacy pool contracts and a local SDK. Proofs are built on the user's machine. Submitting a proof needs an ordinary Ethereum RPC. There is no Lacuna server.

This copy is for **Sepolia**. The proving key in this repository was created on one machine. Use it with test ETH only. A public ceremony and an audit are still required before real funds.

## What gets deployed

The deploy script publishes these contracts, in order, from the wallet in `.env`:

1. `PoseidonT3`, the hash library
2. `LacunaHasher`, linked to that library
3. `LacunaVerifier`, the transact proof checker that matches the key shipped in this repo
4. `LacunaInnocenceVerifier`, the proof-of-innocence checker
5. `LacunaPool`, the note pool
6. `LacunaRelay`, the contract that runs calls and shields the results
7. One call to `setRelay`, which names the relay. That name can be set once.

The deployer wallet becomes the owner unless `OWNER_ADDRESS` names another account, and it becomes the treasury unless `TREASURY_ADDRESS` names another account. For a real deployment, `OWNER_ADDRESS` should be a multisig. The owner cannot be changed later, and the owner cannot withdraw notes.

The owner can schedule the shield fee and the unshield fee from 0% to 1%. Both start at 0.20%, and a change waits 3 days before anyone can apply it. A deposit pays the shield fee. A withdrawal pays the unshield fee. Tokens the relay shields after a swap pay no second fee, so a swap costs the unshield fee once. A call inside that swap can also move a new token onto the executor and shield it with no fee. That is not a deposit path. Use `shieldETH` or `shieldERC20` for a deposit. The owner cannot pause deposits or private sends. Turning proof of innocence on can block public exits, but only after the 3-day delay, and turning it off is immediate. Protocol fees stay in the pool until the treasury calls `withdrawFees`. That call pays only the accrued fees. It cannot take the note balances.

## Before you start

- Node.js 20 or newer
- A Sepolia RPC URL. The script uses a public endpoint if you leave this blank.
- A wallet with Sepolia ETH. That wallet pays for deployment and becomes the owner.

Get Sepolia ETH from a faucet, then check the balance in a wallet before you deploy.

## Deploy on Sepolia

From this folder:

```bash
npm install
cp .env.example .env
```

Edit `.env`:

```bash
SEPOLIA_RPC_URL=https://ethereum-sepolia-rpc.publicnode.com
DEPLOYER_PRIVATE_KEY=0xYOUR_PRIVATE_KEY
TREASURY_ADDRESS=
OWNER_ADDRESS=
```

`DEPLOYER_PRIVATE_KEY` is the only required value. Leave `TREASURY_ADDRESS` empty to name the deployer as the treasury. Leave `OWNER_ADDRESS` empty to name the deployer as the owner. For a real deployment, set `OWNER_ADDRESS` to a multisig before the deploy. If that address is not the deployer, the owner has to call `setRelay` once after the script prints the relay address.

Do not commit `.env`. It is listed in `.gitignore`.

Then:

```bash
npm run deploy:sepolia
```

When it finishes, the addresses are printed and saved to `deployments/sepolia.json`. Keep that file. The pool address and the relay address are the two the SDK needs.

## After deployment

Shield, private send, and unshield go to the pool. A call into another contract, such as a swap or a liquidity add, goes through the relay. Each transaction runs its calls from a fresh executor, so an allowance or a balance does not carry into the next transaction. The proof names the calls, the tokens that should be shielded afterwards, and a minimum amount for each of those tokens. Name every token the calls should return, including leftover of the token you sold. ETH, and any token the proof unshielded, must be spent or shielded; otherwise the transaction reverts. A token that arrives and is not named stays on that transaction's executor. A later transaction cannot take it. Do not approve the relay from a wallet. A shield or a relay re-shield takes `ownerHash`, which is the Poseidon hash of the note key and its blinding factor. The note key itself is not in the transaction.

Private addresses from the SDK start with `0LcnZK`, then the note key and viewing key, then an 8-character checksum. An address with a flipped character is rejected.

The SDK writes output notes to a file only when the caller passes `secretFile`. That file can spend nothing by itself, but it can identify the notes. Do not commit it.

The verifier in `contracts/LacunaVerifier.sol` matches `circuits/build/transact_final.zkey`. `LacunaInnocenceVerifier.sol` matches `circuits/build/innocence_final.zkey`. Deploy this repository as it is. Rebuilding a circuit creates a new verifier, and that verifier has to be deployed again. Do not deploy an older commit of this repository. The first deployment has to be this version.

## Proof of innocence

Proof of innocence is not a live control. Leave `poiRequired` off.

The circuit proves that one note's commitment is in an owner-published set. A private send replaces that commitment, and the set cannot see where the new note came from. If the set includes those new notes, one self-send clears a flagged deposit. If the set includes only deposits, change and payments can never exit while the gate is on. A real check has to carry a deposit label through the transact circuit. This version does not.

`setInnocenceRoot` and turning the gate on wait 3 days. Anyone then calls `applyPoi`. Turning the gate off is immediate, so users can still be let out. The proving key is a single-machine setup, same as transact.

## Checks before a deploy

```bash
npx hardhat test
```

`npm test` does not rebuild the circuits. `npm run circuits` builds a key only when the shipped key is missing. It does not replace a key that is already in the repository.
