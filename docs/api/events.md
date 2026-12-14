<a id="events-top"></a>
# Permit3 Events 


This document provides a comprehensive reference for all events emitted by the Permit3 system.

<a id="core-events"></a>
## Core Events

<a id="permit"></a>
### Permit

Emitted when a permit operation is processed, including allowance updates or transfers.

```solidity
event Permit(
    address indexed owner,    // Token owner who signed the permit
    address indexed token,    // Token address
    address indexed spender,  // Spender who received the allowance
    uint160 amount,           // Updated allowance amount
    uint48 expiration,        // New expiration timestamp
    uint48 timestamp          // Operation timestamp: block.timestamp for the owner's direct call; for a signed permit the signed one (a Decrease's is not stored, nor is an Unlock's; an Unlock that lifts a lock resets the stored timestamp to 0), or block.timestamp for a Lock signed later
);
```

**Use cases:**
- Track allowance changes
- Monitor spending permissions
- Follow allowance changes per owner, token and spender. The event `timestamp` does not identify the Increase that set the current expiration: `Permit` has no mode field, and Decrease and Lock events carry a timestamp too (a Decrease emits its signed timestamp, which nothing stores, and an Unlock's is not stored either; an Unlock that lifts a lock resets the stored timestamp to 0). `allowance()` gives the current expiration and stored timestamp, not the operation that produced them. To attribute the expiration to a specific Increase, decode the transactions' operations and replay them in order

### Approval

Emitted when permissions are set directly through the approve() function.

```solidity
event Approval(
    address indexed owner,    // Token owner
    address indexed token,    // Token contract address
    address indexed spender,  // Approved spender
    uint160 amount,          // Approved amount
    uint48 expiration        // Approval expiration timestamp
);
```

**Use cases:**
- Track direct approval operations
- Monitor permission grants
- Audit approval history

### ApprovalWithTokenId

Emitted when permissions are set for specific NFTs or ERC1155 tokens through the multi-token approve() function.

```solidity
event ApprovalWithTokenId(
    address indexed owner,    // Token owner
    address indexed token,    // Token contract address
    address indexed spender,  // Approved spender
    uint256 tokenId,         // Specific token ID being approved
    uint160 amount,          // Approved amount (1 for ERC721, variable for ERC1155)
    uint48 expiration        // Approval expiration timestamp
);
```

**Use cases:**
- Track individual NFT/ERC1155 token approvals
- Monitor specific token permissions for off-chain services
- Provide full transparency for marketplace integrations
- Distinguish between collection-wide and token-specific approvals

### Lockdown

Emitted when an approval is revoked through the lockdown() function.

```solidity
event Lockdown(
    address indexed owner,   // Token owner
    address token,          // Token contract address
    address spender         // Spender whose approval was revoked
);
```

**Use cases:**
- Security incident monitoring
- Emergency revocation tracking
- Compliance auditing

<a id="nonceinvalidation"></a>
### NonceInvalidated

Emitted when a nonce (salt) is manually invalidated.

```solidity
event NonceInvalidated(
    address indexed owner,   // Account invalidating the nonce
    bytes32 indexed salt     // The invalidated salt/nonce
);
```

**Use cases:**
- Security monitoring
- Tracking revoked permissions
- Audit logging


<a id="event-flow-diagrams"></a>
## Event Flow Diagrams

### Permit Flow

```
┌─────────────┐     ┌─────────────┐     ┌─────────────┐
│ Client      │     │ Permit3     │     │ Token       │
└─────────────┘     └─────────────┘     └─────────────┘
       │                   │                   │
       │  permitCall()     │                   │
       ├──────────────────►│                   │
       │                   │                   │
       │                   │  ERC20.transferFrom()
       │                   ├──────────────────►│
       │                   │                   │
       │                   │  Transfer event   │
       │                   │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤
       │                   │                   │
       │                   │  emit Permit()    │
       │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤                   │
       │                   │                   │
       │                   │  emit NonceUsed() │
       │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤                   │
       │                   │                   │
```

### Allowance Update Flow

```
┌─────────────┐     ┌─────────────┐
│ Client      │     │ Permit3     │
└─────────────┘     └─────────────┘
       │                   │
       │  permitCall()     │
       ├──────────────────►│
       │                   │
       │                   │  Update allowance
       │                   │  internally
       │                   │
       │                   │  emit Permit()
       │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤
       │                   │
       │                   │  emit NonceUsed()
       │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤
       │                   │
```

### Manual Nonce Invalidation Flow

```
┌─────────────┐     ┌─────────────┐
│ Client      │     │ Permit3     │
└─────────────┘     └─────────────┘
       │                   │
       │ invalidateNonces()│
       ├──────────────────►│
       │                   │
       │                   │  Mark nonces
       │                   │  as used
       │                   │
       │                   │  emit NonceInvalidation()
       │◄─ ─ ─ ─ ─ ─ ─ ─ ─ ┤  (for each nonce)
       │                   │
```

<a id="cross-chain-event-considerations"></a>
## Cross-Chain Event Considerations

When using Permit3 across multiple chains, the same events are emitted on each chain where operations occur. To track cross-chain operations:

1. **Common salt/nonce**: The same salt is used across all chains for a single logical operation
2. **Unique chainId**: Each `ChainPermits` structure contains the specific chainId
3. **Consistent timestamp**: Operations use the same timestamp across chains, so every chain orders an expiration update by its signed timestamp, not by when that chain confirms it. Whether an update replaces the expiration still depends on each chain's stored timestamp. The timestamp does not order amount changes.

This allows applications to correlate related events across different blockchains by matching salt, owner, and timestamp values.

<a id="indexing-and-monitoring"></a>
## Indexing and Monitoring

Permit3 events are designed to be easily indexed by subgraphs and monitoring services. Key strategies include:

- Index events by `owner` to track all operations for a specific user
- Index by `token` to monitor activity for specific tokens
- Index by `salt` to identify cross-chain operations
- Do not use the event `timestamp` alone to tell which Increase set the current expiration, or to order amount changes. `allowance()` gives the current expiration and stored timestamp, not the operation that produced them. To attribute the expiration to a specific Increase, decode the transactions' operations and replay them in order

This enables comprehensive analytics and monitoring of cross-chain token permissions.