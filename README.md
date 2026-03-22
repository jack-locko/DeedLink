# DeedLink

On-chain property title registry built for the Stacks blockchain. DeedLink anchors ownership transfers, lien records, and title insurance to Bitcoin finality, providing a tamper-proof, transparent ledger for real estate title management.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Contract Functions Reference](#contract-functions-reference)
  - [Admin Functions](#admin-functions)
  - [Property Registration](#property-registration)
  - [Ownership Transfer](#ownership-transfer)
  - [Lien Management](#lien-management)
  - [Title Insurance](#title-insurance)
  - [Read-Only Functions](#read-only-functions)
- [Error Reference](#error-reference)
- [Protocol Constants](#protocol-constants)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

DeedLink replaces paper-based and siloed title registries with a single, auditable smart contract deployed on Stacks. Because Stacks settles to Bitcoin, every ownership transfer, lien record, and insurance policy issued through DeedLink inherits Bitcoin-grade finality.

The contract enforces a two-step transfer protocol that mirrors the Bitcoin confirmation model: a seller initiates a transfer, funds are placed in escrow, and the deed does not move until a configurable finality window (defaulting to six Stacks blocks, corresponding to six Bitcoin confirmations) has elapsed. Only then can the buyer accept the deed and release the escrow to the seller.

---

## Features

**Property Registration**
- Register properties with a unique parcel identifier, legal description, and appraised value.
- Reverse lookup by parcel ID string for off-chain integration with legal databases.
- Archive (de-list) properties when no liens or pending transfers are outstanding.

**Bitcoin-Anchored Ownership Transfer**
- Two-step escrow transfer: seller initiates, buyer confirms after finality window.
- Escrow held by the contract until the finality block height is reached.
- Either party may cancel before acceptance; funds are returned to the buyer automatically.
- Existing title insurance is invalidated on transfer; the new owner must purchase their own policy.

**Lien Management**
- Record mortgage, tax, mechanics, judgment, and custom lien types against any property.
- Liens are indexed per property (up to 20 per property).
- Only the original lienholder may release a lien.
- Properties with active liens cannot be transferred or archived.

**Title Insurance**
- On-chain insurance policies with a 0.5% premium rate (50 basis points) on coverage amount.
- Policies are valid for approximately one year (52,560 Stacks blocks at ~10 minutes per block).
- Only one active policy per property at a time.
- Insurance is invalidated on ownership transfer.
- Claims workflow: file, approve (with payout), or deny — all on-chain.

**Title Clearance Check**
- A single read-only call reports whether a title is clear (active, no liens, no pending transfer) and whether an in-force insurance policy exists.

**Approved Registrar System**
- The contract owner may authorize third-party registrars (title companies, government agencies) to register properties on behalf of owners.

**Protocol Treasury**
- Insurance premiums accumulate in a contract-managed treasury.
- The contract owner may withdraw treasury funds to any recipient principal.

---

## Architecture

```
DeedLink Contract
|
|-- Admin
|     |-- add-registrar
|     |-- revoke-registrar
|     `-- withdraw-treasury
|
|-- Property Registry
|     |-- register-property
|     |-- update-appraised-value
|     `-- archive-property
|
|-- Ownership Transfer (Escrow + BTC Finality)
|     |-- initiate-transfer
|     |-- accept-transfer
|     `-- cancel-transfer
|
|-- Lien Management
|     |-- record-lien
|     `-- release-lien
|
|-- Title Insurance
|     |-- purchase-insurance
|     |-- file-claim
|     |-- approve-claim
|     `-- deny-claim
|
`-- Read-Only
      |-- get-property / get-property-by-parcel
      |-- get-pending-transfer
      |-- get-lien / get-property-lien-ids / has-active-liens
      |-- get-policy / get-property-policy
      |-- get-claim
      |-- quote-premium
      |-- get-registrar
      |-- get-stats
      `-- is-title-clear
```

---

## Contract Functions Reference

All monetary amounts are denominated in micro-STX (1 STX = 1,000,000 micro-STX).

### Admin Functions

---

#### `add-registrar`

```clarity
(define-public (add-registrar (registrar principal)) ...)
```

Authorizes a principal to register properties on behalf of property owners.

| Parameter | Type | Description |
|-----------|------|-------------|
| registrar | principal | The address to authorize as a registrar |

- Caller must be the contract owner.
- Fails with `ERR-ALREADY-REGISTRAR` if the address is already registered (active or inactive entries are both checked).
- Returns `(ok true)` on success.

---

#### `revoke-registrar`

```clarity
(define-public (revoke-registrar (registrar principal)) ...)
```

Deactivates an existing registrar. The registrar record is preserved for audit purposes but marked inactive.

| Parameter | Type | Description |
|-----------|------|-------------|
| registrar | principal | The registrar address to revoke |

- Caller must be the contract owner.
- Fails with `ERR-REGISTRAR-NOT-FOUND` if the registrar does not exist.
- Returns `(ok true)` on success.

---

#### `withdraw-treasury`

```clarity
(define-public (withdraw-treasury (amount uint) (recipient principal)) ...)
```

Transfers accumulated insurance premium funds from the contract treasury to any recipient.

| Parameter | Type | Description |
|-----------|------|-------------|
| amount | uint | Amount in micro-STX to withdraw |
| recipient | principal | Destination address for the funds |

- Caller must be the contract owner.
- Fails with `ERR-INSUFFICIENT-FUNDS` if `amount` exceeds the current treasury balance.
- Returns `(ok true)` on success.

---

### Property Registration

---

#### `register-property`

```clarity
(define-public (register-property
    (parcel-id         (string-ascii 64))
    (legal-description (string-ascii 256))
    (owner             principal)
    (appraised-value   uint)) ...)
```

Records a new property on-chain and assigns it a unique numeric property ID.

| Parameter | Type | Description |
|-----------|------|-------------|
| parcel-id | string-ascii 64 | Legal parcel or APN identifier; must be unique |
| legal-description | string-ascii 256 | Full legal description of the property |
| owner | principal | The property owner's Stacks address |
| appraised-value | uint | Current appraised value in micro-STX |

- Caller must be either the `owner` themselves or an approved registrar.
- `parcel-id` and `legal-description` must be non-empty.
- `appraised-value` must be greater than zero.
- Fails with `ERR-PROPERTY-EXISTS` if `parcel-id` has already been registered.
- Returns `(ok property-id)` where `property-id` is the new unique numeric identifier.

---

#### `update-appraised-value`

```clarity
(define-public (update-appraised-value (property-id uint) (new-value uint)) ...)
```

Updates the on-chain appraised value for a property.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |
| new-value | uint | New appraised value in micro-STX |

- Only the current property owner may call this function.
- Property must be active.
- Returns `(ok true)` on success.

---

#### `archive-property`

```clarity
(define-public (archive-property (property-id uint)) ...)
```

Marks a property as inactive (archived/de-listed). The record is preserved for historical reference.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |

- Only the current property owner may call this function.
- Fails with `ERR-PROPERTY-ENCUMBERED` if any active liens exist.
- Fails with `ERR-TRANSFER-PENDING` if a transfer is currently in escrow.
- Returns `(ok true)` on success.

---

### Ownership Transfer

The transfer process is a two-step escrow flow designed to mirror Bitcoin's confirmation model. Funds are locked the moment a transfer is initiated and released only after a finality window has elapsed.

---

#### `initiate-transfer`

```clarity
(define-public (initiate-transfer
    (property-id  uint)
    (buyer        principal)
    (agreed-price uint)
    (btc-anchor   uint)) ...)
```

Step 1. The seller initiates a transfer. The buyer's agreed price is transferred into contract escrow immediately. The deed does not move until `accept-transfer` is called after the finality window.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |
| buyer | principal | The buyer's Stacks address |
| agreed-price | uint | Sale price in micro-STX; deducted from buyer immediately |
| btc-anchor | uint | Current Bitcoin block height (informational, stored for audit) |

- Caller must be the current property owner.
- Property must be active with no active liens and no existing pending transfer.
- Buyer and seller must be different principals.
- Buyer must have sufficient STX balance to cover `agreed-price`.
- Sets `finality-block` to `stacks-block-height + BTC-FINALITY-BLOCKS` (default: 6 blocks).
- Returns `(ok true)` on success.

---

#### `accept-transfer`

```clarity
(define-public (accept-transfer (property-id uint)) ...)
```

Step 2. The buyer confirms and accepts the deed after the finality window has passed. Escrow is released to the seller and on-chain ownership is updated.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |

- Only the buyer named in the pending transfer may call this function.
- `stacks-block-height` must be greater than or equal to `finality-block`.
- Existing title insurance is automatically invalidated; the new owner must purchase a new policy.
- Returns `(ok true)` on success.

---

#### `cancel-transfer`

```clarity
(define-public (cancel-transfer (property-id uint)) ...)
```

Cancels a pending transfer and returns escrowed funds to the buyer.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |

- Either the seller or the buyer may cancel at any time before acceptance.
- Escrow is returned to the buyer automatically.
- Returns `(ok true)` on success.

---

### Lien Management

---

#### `record-lien`

```clarity
(define-public (record-lien
    (property-id uint)
    (lien-type   (string-ascii 32))
    (amount      uint)
    (notes       (string-ascii 128))) ...)
```

Records a financial lien against a property. Common lien types include `"mortgage"`, `"tax"`, `"mechanics"`, `"judgment"`, and `"other"`.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |
| lien-type | string-ascii 32 | Category of lien (e.g., "mortgage", "tax") |
| amount | uint | Lien amount in micro-STX |
| notes | string-ascii 128 | Free-text notes for the lien record |

- Caller must be the current property owner or the contract owner (for regulatory/tax liens).
- Property must be active.
- `amount` must be greater than zero and not exceed `MAX-LIEN-AMOUNT` (1,000,000,000,000,000 micro-STX).
- A property may have at most 20 lien records in its index.
- Returns `(ok lien-id)` where `lien-id` is the new unique numeric identifier.

---

#### `release-lien`

```clarity
(define-public (release-lien (lien-id uint)) ...)
```

Marks a lien as released by recording the release block height.

| Parameter | Type | Description |
|-----------|------|-------------|
| lien-id | uint | Numeric lien identifier |

- Only the original lienholder (the principal who called `record-lien`) may release the lien.
- Fails if the lien has already been released.
- Returns `(ok true)` on success.

---

### Title Insurance

---

#### `purchase-insurance`

```clarity
(define-public (purchase-insurance
    (property-id     uint)
    (coverage-amount uint)) ...)
```

Issues a title insurance policy for the caller's property. The premium is collected immediately and added to the contract treasury.

| Parameter | Type | Description |
|-----------|------|-------------|
| property-id | uint | Numeric property identifier |
| coverage-amount | uint | Insured amount in micro-STX |

- Caller must be the current property owner.
- Property must be active.
- Only one active policy may exist per property at a time.
- Premium = `coverage-amount * 50 / 10000` (0.5%).
- Policy expires after `INSURANCE-DURATION-BLOCKS` (52,560 blocks, approximately one year).
- Returns `(ok policy-id)` where `policy-id` is the new unique numeric identifier.

---

#### `file-claim`

```clarity
(define-public (file-claim
    (policy-id    uint)
    (claim-amount uint)
    (description  (string-ascii 256))) ...)
```

Files an insurance claim against an active, non-expired policy.

| Parameter | Type | Description |
|-----------|------|-------------|
| policy-id | uint | Numeric policy identifier |
| claim-amount | uint | Amount claimed in micro-STX; cannot exceed coverage amount |
| description | string-ascii 256 | Description of the title defect or loss |

- Only the insured principal (original policy purchaser) may file a claim.
- Policy must be active and not expired.
- `claim-amount` must be greater than zero and not exceed the policy's coverage amount.
- `description` must be non-empty.
- Claim is created with status `"pending"`.
- Returns `(ok claim-id)` where `claim-id` is the new unique numeric identifier.

---

#### `approve-claim`

```clarity
(define-public (approve-claim (claim-id uint)) ...)
```

Approves a pending insurance claim and transfers the claim amount from the treasury to the claimant.

| Parameter | Type | Description |
|-----------|------|-------------|
| claim-id | uint | Numeric claim identifier |

- Only the contract owner may approve claims.
- Claim must be in `"pending"` status.
- Treasury must hold sufficient funds to cover the claim amount.
- Claim status is updated to `"paid"` and `paid-amount` is recorded.
- Returns `(ok true)` on success.

---

#### `deny-claim`

```clarity
(define-public (deny-claim (claim-id uint)) ...)
```

Denies a pending insurance claim with no payment.

| Parameter | Type | Description |
|-----------|------|-------------|
| claim-id | uint | Numeric claim identifier |

- Only the contract owner may deny claims.
- Claim must be in `"pending"` status.
- Claim status is updated to `"denied"`.
- Returns `(ok true)` on success.

---

### Read-Only Functions

All read-only functions are free to call and do not modify state.

---

#### `get-property`

```clarity
(define-read-only (get-property (property-id uint)))
```

Returns the full property record for a given numeric property ID, or `none` if not found.

---

#### `get-property-by-parcel`

```clarity
(define-read-only (get-property-by-parcel (parcel-id (string-ascii 64))))
```

Returns the full property record for a given parcel ID string, or `none` if not found.

---

#### `get-property-id-by-parcel`

```clarity
(define-read-only (get-property-id-by-parcel (parcel-id (string-ascii 64))))
```

Returns a map of `{ property-id: uint }` for the given parcel ID string, enabling numeric ID lookup.

---

#### `get-pending-transfer`

```clarity
(define-read-only (get-pending-transfer (property-id uint)))
```

Returns the pending transfer record for a property, or `none` if no transfer is in progress.

---

#### `get-lien`

```clarity
(define-read-only (get-lien (lien-id uint)))
```

Returns the full lien record for a given lien ID, or `none` if not found.

---

#### `get-property-lien-ids`

```clarity
(define-read-only (get-property-lien-ids (property-id uint)))
```

Returns a map of `{ lien-ids: (list 20 uint) }` listing all lien IDs recorded against the property.

---

#### `has-active-liens`

```clarity
(define-read-only (has-active-liens (property-id uint)))
```

Returns `true` if the property has at least one unreleased lien, `false` otherwise.

---

#### `get-policy`

```clarity
(define-read-only (get-policy (policy-id uint)))
```

Returns the full insurance policy record for a given policy ID, or `none` if not found.

---

#### `get-property-policy`

```clarity
(define-read-only (get-property-policy (property-id uint)))
```

Returns the current insurance policy record associated with a property, or `none` if no policy exists.

---

#### `get-claim`

```clarity
(define-read-only (get-claim (claim-id uint)))
```

Returns the full insurance claim record for a given claim ID, or `none` if not found.

---

#### `quote-premium`

```clarity
(define-read-only (quote-premium (coverage-amount uint)))
```

Returns `(ok premium)` where `premium` is the micro-STX cost to insure the given coverage amount. Useful for UI pre-calculation before calling `purchase-insurance`.

---

#### `get-registrar`

```clarity
(define-read-only (get-registrar (registrar principal)))
```

Returns the registrar record for the given principal, or `none` if not found. Includes `active`, `added-at`, and `added-by` fields.

---

#### `get-stats`

```clarity
(define-read-only (get-stats))
```

Returns global protocol statistics:

```
{
  total-properties: uint,
  total-liens:      uint,
  total-policies:   uint,
  total-claims:     uint,
  treasury-balance: uint,
  current-block:    uint
}
```

---

#### `is-title-clear`

```clarity
(define-read-only (is-title-clear (property-id uint)))
```

Comprehensive title status check. Returns:

```
(ok {
  clear:   bool,   ;; true if active, no active liens, no pending transfer
  insured: bool,   ;; true if a non-expired active policy exists
  owner:   principal
})
```

Returns `ERR-PROPERTY-NOT-FOUND` if the property does not exist.

---

## Error Reference

| Code | Constant | Description |
|------|----------|-------------|
| u100 | ERR-NOT-AUTHORIZED | Caller lacks permission for this operation |
| u101 | ERR-PROPERTY-NOT-FOUND | Property ID does not exist or is inactive |
| u102 | ERR-PROPERTY-EXISTS | Parcel ID is already registered |
| u103 | ERR-INVALID-PRICE | Amount or value is zero or otherwise invalid |
| u104 | ERR-NOT-OWNER | Caller is not the current property owner |
| u105 | ERR-LIEN-NOT-FOUND | Lien ID does not exist or is already released |
| u106 | ERR-LIEN-EXISTS | (Reserved) |
| u107 | ERR-LIEN-ACTIVE | (Reserved) |
| u108 | ERR-INSURANCE-NOT-FOUND | Policy ID does not exist or is inactive |
| u109 | ERR-INSURANCE-EXISTS | An active policy already exists for this property |
| u110 | ERR-INSURANCE-EXPIRED | Policy has expired; a new one must be purchased |
| u111 | ERR-TRANSFER-PENDING | A transfer is already in progress for this property |
| u112 | ERR-NO-TRANSFER-PENDING | No pending transfer found for this property |
| u113 | ERR-NOT-BUYER | Caller is not the designated buyer for this transfer |
| u114 | ERR-INSUFFICIENT-FUNDS | Insufficient STX balance or treasury funds |
| u115 | ERR-INVALID-PARAM | A parameter failed a validation check |
| u116 | ERR-REGISTRAR-NOT-FOUND | Registrar address not found |
| u117 | ERR-ALREADY-REGISTRAR | Address is already registered as a registrar |
| u118 | ERR-PROPERTY-ENCUMBERED | Property has active liens; operation not permitted |
| u119 | ERR-CLAIM-NOT-FOUND | Claim ID does not exist |
| u120 | ERR-CLAIM-RESOLVED | Claim has already been approved, denied, or paid |

---

## Protocol Constants

| Constant | Value | Description |
|----------|-------|-------------|
| INSURANCE-PREMIUM-BPS | 50 | Premium rate in basis points (0.5% of coverage) |
| BASIS-POINTS-DENOM | 10,000 | Denominator for basis point calculations |
| INSURANCE-DURATION-BLOCKS | 52,560 | Policy lifetime in Stacks blocks (~1 year) |
| BTC-FINALITY-BLOCKS | 6 | Blocks to wait before a transfer can be accepted |
| MAX-LIEN-AMOUNT | 1,000,000,000,000,000 | Maximum lien amount in micro-STX (1 billion STX) |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test tooling)
- [Git](https://git-scm.com/)

### Install Clarinet

**macOS (Homebrew)**

```bash
brew install clarinet
```

**Linux / Windows (via cargo)**

```bash
cargo install clarinet
```

**Verify installation**

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone https://github.com/your-org/deedlink.git
cd deedlink
```

### Initialize the Clarinet Project

If starting from scratch, initialize a new Clarinet project and add the contract:

```bash
clarinet new deedlink
cd deedlink
clarinet contract new deedlink
```

Copy the contract source into `contracts/deedlink.clar`.

### Project Structure

```
deedlink/
  contracts/
    deedlink.clar          # Main contract
  tests/
    deedlink_test.ts       # Clarinet test suite
  Clarinet.toml            # Project configuration
  settings/
    Devnet.toml            # Local devnet settings
    Testnet.toml           # Testnet deployment settings
    Mainnet.toml           # Mainnet deployment settings
```

---

## Running Tests

### Check the Contract

Validate syntax and run static analysis:

```bash
clarinet check
```

### Launch the Clarinet Console

Interact with the contract in a local REPL:

```bash
clarinet console
```

Example console session:

```clarity
;; Register a property
(contract-call? .deedlink register-property
  "APN-001-234-567"
  "Lot 5, Block 12, Maplewood Subdivision"
  tx-sender
  u500000000000)

;; Check title status
(contract-call? .deedlink is-title-clear u1)

;; Quote a premium for 500 STX coverage
(contract-call? .deedlink quote-premium u500000000)
```

### Run the Test Suite

```bash
clarinet test
```

For verbose output:

```bash
clarinet test --reporter verbose
```

### Devnet Integration Testing

Start a local devnet environment with pre-funded accounts:

```bash
clarinet integrate
```

This launches a local Bitcoin node, Stacks node, and API server. Use the Devnet.toml configuration to adjust block times and funded addresses.

---

## Deployment

### Testnet Deployment

1. Configure `settings/Testnet.toml` with your deployer address and mnemonic.

2. Ensure the deployer wallet has sufficient STX for deployment fees. Testnet STX are available from the [Stacks Testnet Faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Deploy the contract:

```bash
clarinet deployments generate --low-cost --testnet
clarinet deployments apply --testnet
```

4. Verify deployment on the [Hiro Explorer (Testnet)](https://explorer.hiro.so/?chain=testnet) by searching for your deployer address.

### Mainnet Deployment

> Review the contract thoroughly and complete a full audit before deploying to mainnet. All state changes are permanent and funds held in escrow or treasury are controlled by the contract logic.

1. Configure `settings/Mainnet.toml` with your deployer address and mnemonic.

2. Confirm sufficient STX balance in the deployer wallet for transaction fees.

3. Generate and review the deployment plan:

```bash
clarinet deployments generate --low-cost --mainnet
```

Review the generated plan in `deployments/` before proceeding.

4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

5. Verify the deployment on the [Hiro Explorer (Mainnet)](https://explorer.hiro.so/).

6. Call `add-registrar` to authorize any trusted third-party registrar addresses before opening the registry for use.

### Post-Deployment Checklist

- [ ] Confirm contract deployment on the explorer.
- [ ] Verify `get-stats` returns zeroed initial state.
- [ ] Test `register-property` with a known parcel ID.
- [ ] Test `initiate-transfer` and `accept-transfer` end-to-end on testnet.
- [ ] Confirm `is-title-clear` returns expected results.
- [ ] Document the deployed contract address for integration by front-end clients.

---

## Security Considerations

**Contract Owner Privilege**
The deployer address (`CONTRACT-OWNER`) holds elevated permissions: adding/revoking registrars, withdrawing the treasury, and resolving insurance claims. This key should be protected with a hardware wallet or multisig scheme in production.

**Escrow Risk**
Funds transferred by the buyer during `initiate-transfer` are held by the contract until `accept-transfer` or `cancel-transfer` is called. The contract contains no time-based expiration for pending transfers; ensure cancellation procedures are communicated clearly to all parties.

**Lien Index Limit**
Each property supports a maximum of 20 lien records in its index. Properties that accumulate more than 20 liens will cause `append-lien-to-property` to panic via `unwrap-panic`. Monitor high-activity properties accordingly.

**Insurance Finality on Transfer**
Title insurance is automatically voided on ownership transfer. The new owner is responsible for purchasing a fresh policy. This behavior should be surfaced clearly in any user interface.

**No Oracle Integration**
Appraised values are self-reported by the property owner or registrar. DeedLink does not integrate with an external price oracle. Users and insurers should treat on-chain appraised values as informational rather than authoritative.

**Bitcoin Anchor Block**
The `btc-anchor` parameter passed to `initiate-transfer` is informational only and is stored for audit purposes. The contract does not call a Bitcoin light client or oracle to verify the provided block height.

---

## License

This project is licensed under the MIT License. See `LICENSE` for details.