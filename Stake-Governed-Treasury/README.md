# Stake-Decay-Gov

## Overview

Stake-Decay-Gov is a time-weighted governance smart contract that implements conviction voting on the Stacks blockchain. Proposals accumulate conviction over time based on how long tokens are staked on them. The longer tokens remain staked, the more influence they carry. When tokens are withdrawn, conviction decays exponentially, discouraging mercenary voting and incentivizing long-term commitment.

---

## How It Works

### Conviction Accumulation

Conviction is computed per block using an exponential moving average formula:

```
C(t) = C(t-1) * (ALPHA / ALPHA-DENOM) + total-staked
```

Where `ALPHA = 9000` and `ALPHA-DENOM = 10000`, meaning each block the existing conviction retains 90% of its value before the currently staked amount is added. This rewards patience — tokens left staked longer produce exponentially more conviction than tokens staked briefly.

Conviction is computed in steps capped at `MAX-DECAY-STEPS = 50` to bound computation costs.

### Conviction Threshold

Each proposal has a dynamic threshold that must be met before execution. The threshold is:

```
threshold = max(
  total-supply * 5%,
  total-supply * 20% * requested-amount / treasury-balance
)
```

Larger funding requests relative to the treasury require proportionally higher conviction, while the 5% floor prevents trivially small thresholds for low-value proposals.

---

## Key Parameters

| Parameter | Value | Description |
|---|---|---|
| `ALPHA` | 9000 / 10000 | Conviction decay rate per block (90%) |
| `MAX-DECAY-STEPS` | 50 | Maximum blocks simulated per conviction update |
| `PROPOSAL-DURATION` | 1440 blocks | Active window per proposal (~10 days) |
| `MIN-PROPOSER-BALANCE` | 100,000 tokens | Minimum balance required to create a proposal |
| `MAX-PROPOSALS-PER-USER` | 10 | Maximum concurrent active proposals per user |
| `MIN-CONVICTION-RATIO` | 5% | Minimum threshold floor (5% of total supply) |
| `CONVICTION-WEIGHT` | 20% | Scaling weight for dynamic threshold |

---

## Contract Architecture

### Token System

The contract includes a built-in fungible governance token tracked via `token-balances`. Tokens are minted by the admin and used to stake on proposals. Standard transfer functionality is provided.

### Treasury

A shared treasury holds funds subject to governance. Users deposit tokens via `fund-treasury`. Executed proposals transfer the requested amount directly to the designated beneficiary.

### Proposals

Each proposal stores:

- Proposer address and beneficiary address
- Requested funding amount
- Title and description
- Conviction accumulator and last-update block
- Creation, expiry, and finalization timestamps
- Status: `active`, `executed`, `cancelled`, or `expired`

### Stakes

Each stake entry stores the staker's current staked amount and the block at which it was last updated. Staking additional tokens or withdrawing triggers a conviction checkpoint to ensure the accumulator is current before the staked amount changes.

---

## Public Functions

### Token Functions

**`mint (recipient principal) (amount uint)`**
Mints governance tokens to a recipient. Admin only.

**`burn (amount uint)`**
Burns the caller's own tokens, reducing total supply.

**`token-transfer (to principal) (amount uint)`**
Transfers tokens between principals. Cannot transfer to self. Blocked while paused.

**`fund-treasury (amount uint)`**
Deposits tokens from the caller's balance into the governance treasury.

---

### Proposal Lifecycle

**`create-proposal (title) (description) (requested-amount) (beneficiary)`**
Creates a new funding proposal. The caller must hold at least `MIN-PROPOSER-BALANCE` tokens and must not already have `MAX-PROPOSALS-PER-USER` active proposals. The requested amount cannot exceed the current treasury balance.

**`stake-on-proposal (pid uint) (amount uint)`**
Stakes tokens on an active proposal to build conviction. Checkpoints conviction before updating the staked total. Tokens are transferred to the contract and locked until withdrawn.

**`withdraw-stake (pid uint) (amount uint)`**
Withdraws part or all of a stake from a proposal. Conviction is checkpointed before the stake is reduced. Withdrawing reduces conviction growth going forward but does not zero out accumulated conviction instantly.

**`execute-proposal (pid uint)`**
Executes a proposal if it has met its conviction threshold and has not expired. Transfers the requested amount from the treasury to the beneficiary and marks the proposal as executed.

**`cancel-proposal (pid uint)`**
Cancels an active proposal. Only the original proposer or the admin may call this.

**`mark-expired (pid uint)`**
Marks a proposal as expired once the current block is at or past `expires-at`. Callable by anyone.

**`reclaim-stake (pid uint)`**
Reclaims staked tokens from a cancelled or expired proposal. Only the staker can reclaim their own tokens.

---

### Admin Functions

**`pause`**
Pauses all state-changing functions. Admin only.

**`unpause`**
Unpauses the contract. Admin only.

**`transfer-admin (new-admin principal)`**
Initiates a two-step admin transfer. The new admin must call `accept-admin` to complete the transfer.

**`accept-admin`**
Completes an admin transfer. Must be called by the pending admin.

**`cancel-admin-transfer`**
Cancels a pending admin transfer. Admin only.

**`emergency-withdraw (amount uint)`**
Withdraws tokens from the treasury directly to the admin wallet. The contract must be paused before this function can be called.

---

## Read-Only Functions

| Function | Description |
|---|---|
| `get-proposal (pid)` | Returns full proposal data |
| `get-stake (pid voter)` | Returns stake entry for a voter on a proposal |
| `get-token-balance (user)` | Returns token balance for a user |
| `get-total-supply` | Returns total token supply |
| `get-treasury-balance` | Returns current treasury balance |
| `get-proposal-count` | Returns total number of proposals created |
| `get-voter-total-staked (voter)` | Returns aggregate staked amount across all proposals |
| `get-voter-proposal-count (voter)` | Returns active proposal count for a user |
| `get-live-conviction (pid)` | Returns simulated current conviction without writing state |
| `get-proposal-threshold (pid)` | Returns the conviction threshold for a proposal |
| `is-threshold-met (pid)` | Returns whether the live conviction meets the threshold |
| `get-conviction-progress (pid)` | Returns live conviction as a percentage of threshold (scaled by 100) |
| `is-paused` | Returns current pause state |
| `get-admin` | Returns current admin principal |
| `get-pending-admin` | Returns pending admin principal if a transfer is in progress |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | ERR-NOT-AUTHORIZED | Caller is not permitted to perform this action |
| u101 | ERR-PROPOSAL-NOT-FOUND | Proposal ID does not exist |
| u103 | ERR-PROPOSAL-INACTIVE | Proposal is not in an active state |
| u105 | ERR-INSUFFICIENT-BALANCE | Caller does not have enough tokens |
| u106 | ERR-NO-STAKE | Caller has no stake on this proposal |
| u107 | ERR-CONVICTION-NOT-MET | Proposal has not reached its conviction threshold |
| u108 | ERR-ZERO-AMOUNT | Amount must be greater than zero |
| u109 | ERR-PROPOSAL-EXPIRED | Proposal has passed its expiry block |
| u111 | ERR-PAUSED | Contract is paused |
| u112 | ERR-TREASURY-INSUFFICIENT | Treasury does not have enough funds |
| u113 | ERR-NOT-YET-EXPIRED | Proposal has not reached its expiry block yet |
| u114 | ERR-SELF-TRANSFER | Cannot transfer tokens to yourself |
| u115 | ERR-INVALID-ADMIN | Invalid admin address for transfer |
| u116 | ERR-PROPOSAL-STILL-ACTIVE | Proposal must be cancelled or expired for this action |
| u117 | ERR-WITHDRAW-EXCEEDS-STAKE | Withdrawal amount exceeds current stake |
| u119 | ERR-EXCEEDS-TREASURY | Requested amount exceeds current treasury balance |
| u120 | ERR-INVALID-RECIPIENT | Recipient address is not valid (e.g. contract itself) |
| u121 | ERR-INVALID-BENEFICIARY | Beneficiary address is not valid |
| u122 | ERR-EMPTY-STRING | Title or description cannot be empty |

---