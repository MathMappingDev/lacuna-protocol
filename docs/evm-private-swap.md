# Lacuna on EVM — private swap flow

A private swap is **one Ethereum transaction**. The DEX never sees the user’s note or wallet. It only sees the Lacuna relay.

This document describes the live EVM path (`LacunaPool` + `LacunaRelay`). Proofs are built on the user’s device. There is no Lacuna server.

---

## What the user starts with

A private note of token A already sits in the pool (from an earlier shield). Spend and viewing keys stay on the device. Lacuna addresses start with `0LcnZK`.

---

## Step by step

### 1. The wallet builds a proof

The proof spends the input note and unshields the amount to the **Lacuna Relay**, not to the DEX.

It also locks two things so a relayer cannot change the job:

- the exact calls to run (for example approve, then swap), in order
- which tokens must be shielded again afterwards (the token bought, and leftover of the token sold)

That lock is the proof’s `externalHash`. If the submitted call list or shield list does not match, the transaction reverts.

### 2. One call: `transactAndCall`

In a single transaction the relay does the following:

1. **Unshield.** The pool checks the Groth16 proof and pays the public amount to the relay. The unshield fee applies (default 0.20%). If the owner has turned on proof of innocence, each spent nullifier also needs a `proveInnocence` marker against the current association-set root. That marker is a separate transaction before the swap.
2. **Calls.** The relay runs the named calls, in order, against the DEX or router. Those calls cannot hit the pool or the relay itself.
3. **Re-shield.** The calls run from a fresh executor. For each named token, the relay measures what that executor gained and shields it back into a new note, as long as the gain is at least the `minAmount` named in the proof. This return does not pay the shield fee. The only protocol fee on the swap is the unshield fee on the way out. ETH and the token that was unshielded must be fully spent or named; otherwise the transaction reverts.
4. **Leftover.** A token that arrives but was **not named** in the proof stays on the relay. A later call can take it. That is why leftover of the input token must be listed even if the expected leftover is zero.

If any DEX call fails, the whole transaction reverts. No notes are spent and nothing is unshielded.

### 3. What the user ends with

Typically:

- a new private note of the bought token
- a new private note of leftover input, if that token was listed and any amount came back

The user’s wallet is never the swap recipient. The DEX sees only the relay swapping.

---

## Fees

| Action | Protocol fee |
| --- | --- |
| Shield (a new deposit) | 0.20% by default, owner-capped at 1% |
| Unshield (amount leaving the pool, including a swap) | 0.20% by default, owner-capped at 1% |
| Re-shield of tokens a swap or call sends back | None. The note is the full amount gained |
| Private send (no public exit) | None |

The treasury can withdraw accrued fees only. It cannot take note balances.

---

## What must be named in the proof

Name every token the calls should return, including leftover of the token sold.

| Named | Result |
| --- | --- |
| Bought token | Shielded back to the user as a new note |
| Leftover of the sold token | Shielded back if any amount remains on the relay |
| Not named | Stays on that transaction's executor. A later transaction cannot take it |

---

## What the DEX sees

Only the relay contract. It does not see the original note, the viewing key, or the user’s Lacuna address.

---

## Failure behaviour

- Bad proof, wrong recipient, or a call list that does not match the proof → revert.
- DEX call reverts → the whole swap reverts.
- Nothing is half-done. Notes stay unspent.

---

## Related paths (not a swap)

- **Shield** — deposit ETH, ERC-20, or an ERC-721 into a note.
- **Private send** — spend notes and create new notes with no public exit. No protocol fee.
- **Unshield** — withdraw to a public address. Unshield fee applies. When proof of innocence is on, prove first.
- **Proof of innocence** — a second Groth16 circuit: the spent note’s nullifier sits in an owner-published association set. Private sends are not gated. An empty set plus `poiRequired` bricks public exits.

A swap is the unshield-to-relay + calls + re-shield path above, not a separate pool instruction.
