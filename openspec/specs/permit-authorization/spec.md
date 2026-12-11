# Permit authorization specification

## Purpose

Source-derived baseline at `eco/permit3@ee41d83f499e3ce05dd4295d7aae4cab01644b93`. This records existing contract behavior, not a new approved PRD, audit certification or live deployment verification. Existing test paths identify suites to exercise; no passing result is asserted here.

## Requirements

### Requirement: permit3.authorization.R001 | Bind authorization and consume its nonce

Single-chain permit authorization SHALL bind owner, salt, deadline, timestamp and the current chain's permit operations. The call SHALL reject an empty permit array and a timestamp after the signature deadline. A successful authorization SHALL consume its owner's salt through nonce validation and require a valid signature.

#### Scenario: Signature expires

- **WHEN** the current timestamp exceeds the signed deadline
- **THEN** permit execution reverts with `SignatureExpired`.

#### Scenario: Replay a consumed salt

- **WHEN** an otherwise valid authorization reuses an already consumed owner's salt
- **THEN** nonce validation rejects the replay rather than executing its operations again.

### Requirement: permit3.authorization.R002 | Bind cross-chain membership

A cross-chain permit SHALL match the executing chain ID, derive the current chain's permit hash, validate its Merkle proof and verify a signature binding the resulting root with owner, salt, deadline and timestamp.

#### Scenario: Wrong executing chain

- **WHEN** the submitted permit chain ID differs from the executing chain
- **THEN** the call rejects with `WrongChainId` before processing permit operations.

## Source and test evidence

| Requirement | Source at pinned revision | Existing test suites |
| --- | --- | --- |
| R001 | `src/Permit3.sol:101-125` | `test/Permit3.t.sol` |
| R002 | `src/Permit3.sol:157-188` | `test/Permit3Edge.t.sol`, `test/Permit3Witness.t.sol` |

## Change and verification boundary

Link accepted product IDs for future changes; review technical specifications before implementation specifications and implementation specifications before development, with team and independent-agent review at both gates. Run the repository's Foundry commands and record exact source SHA, coverage scope and results. A prepared coverage check is not enforced branch protection. Follow `SECURITY.md` before sharing any security-relevant finding or fix.
