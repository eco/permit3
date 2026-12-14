<a id="erc7702-integration-top"></a>
# ERC-7702 Token Approver Integration Guide

<a id="overview"></a>
## Overview

The `ERC7702TokenApprover` contract is designed to work with ERC-7702 to enable EOAs (Externally Owned Accounts) to batch approve their tokens to the Permit3 contract in a single transaction. Permit operations are a separate step: the owner then calls Permit3 directly.

This integration provides a seamless user experience by leveraging Account Abstraction capabilities to eliminate approval friction. Direct permit calls from the owner need no signature, because `msg.sender` is the owner.

<a id="how-erc-7702-works"></a>
##  How ERC-7702 Works

ERC-7702 lets an EOA delegate to contract code:
1. **Authorization List**: A set-code transaction (type `0x04`) carries a list of signed authorizations, each `[chain_id, address, nonce, y_parity, r, s]`
2. **Delegation Indicator**: For each valid authorization, the EOA's code is set to `0xef0100 || address`, so the EOA runs the code at `address`
3. **Persistence**: The delegation stays in place after the transaction, until a later authorization replaces it (an authorization to the zero address clears it)

An authorization is signed over `keccak256(0x05 || rlp([chain_id, address, nonce]))`. It is not EIP-712 typed data. `nonce` is the authorizing account's nonce, plus 1 if that account also sends the transaction. See [EIP-7702](https://eips.ethereum.org/EIPS/eip-7702).

**Library support:** ethers v5 cannot serialize transaction type `0x04`, so it cannot send the set-code transaction. Use a client that supports EIP-7702 for that transaction (viem 2.24.0 or later, or ethers v6 6.14.0 or later). The Permit3 calls in this guide are ordinary transactions, and their encodings below work with ethers v5. See the [ERC-7702 example](../examples/erc7702-example.md#authorization-and-transaction-type) for working code.

<a id="usage-pattern"></a>
##  Usage Pattern

### 1.  Deploy the ERC7702TokenApprover

```solidity
// Deploy with the Permit3 contract address
ERC7702TokenApprover approver = new ERC7702TokenApprover(PERMIT3_ADDRESS);
```

### 2.  Create ERC-7702 Transaction

Users create an ERC-7702 transaction that:
- **Authorizes delegation** to the `ERC7702TokenApprover` contract
- **Calls `approve(address[] erc20Tokens, address[] erc721Tokens, address[] erc1155Tokens)`** on itself via delegatecall to batch approve tokens

Permit operations are not part of the approver. The owner sends them to Permit3 in a second, ordinary transaction: `permit(AllowanceOrTransfer[] permits)` on the Permit3 contract.

### 3.  Result

In two transactions, the user can:
- Set approvals for all specified tokens to Permit3: infinite ERC20 allowances, and `setApprovalForAll` for ERC721 and ERC1155 collections
- Execute permit operations (allowance modifications, transfers, etc.) on Permit3
- All without requiring separate signatures or one approval transaction per token

<a id="contract-functions"></a>
##  Contract Functions

###  Core Functions

#### Batch Token Approval
```solidity
function approve(
    address[] calldata erc20Tokens,
    address[] calldata erc721Tokens,
    address[] calldata erc1155Tokens
) external
```

Batch approves the specified tokens to the Permit3 contract.

**Parameters:**
- `erc20Tokens`: ERC20 token contract addresses
- `erc721Tokens`: ERC721 collection addresses
- `erc1155Tokens`: ERC1155 collection addresses

**Behavior:**
- ERC20: sets `allowance[msg.sender][PERMIT3] = type(uint256).max` for each token
- ERC721 and ERC1155: calls `setApprovalForAll(PERMIT3, true)` for each collection
- Reverts with `NoTokensProvided` if all three arrays are empty, and with `ZeroAddress` if any address is zero
- Reverts if any approval fails

#### Permit3 Address
```solidity
function PERMIT3() external view returns (address)
```

Returns the Permit3 contract that receives the approvals.

#### Permit Execution (on Permit3, not on the approver)
```solidity
// Permit3.permit, called by the owner
function permit(IPermit3.AllowanceOrTransfer[] memory permits) external
```

The approver has no `permit` function. The owner executes permit operations by calling this overload on Permit3 itself, without a signature.

**Parameters:**
- `permits`: Array of permit operations to execute on the current chain

**Behavior:**
- `msg.sender` is the token owner for the permit operations
- Uses `block.timestamp` as the operation timestamp
- No signature verification and no chain ID (the call runs on the chain it is sent to)

<a id="important-notes"></a>
##  Important Notes

###  ERC-7702 Only Design

This contract is **specifically designed for ERC-7702 delegatecalls**. When called directly:
- `approve()`: Approvals are set for the contract itself, not the caller
- This is not useful behavior and should be avoided

###  Modular Usage Patterns

#### Option 1: Approval Only
```javascript
// ERC-7702 transaction to the user's own address: just approve ERC20 tokens
// approve(erc20Tokens, erc721Tokens, erc1155Tokens)
data: approver.interface.encodeFunctionData("approve", [tokens, [], []])
```

#### Option 2: Permit Only
```javascript
// Plain transaction to Permit3, sent by the owner: just execute permits (requires prior approvals).
// The full Permit3 ABI has several permit overloads, so select this one by its signature key.
to: permit3.address,
data: permit3.interface.encodeFunctionData("permit((uint48,bytes32,address,uint160)[])", [permits])
```

#### Option 3: Combined Operations
```javascript
// Two transactions, sent in order by the owner: the approver has no permit function and no multicall
// 1. ERC-7702 transaction to the user's own address: approve tokens
{ to: userAddress, data: approver.interface.encodeFunctionData("approve", [tokens, [], []]) /* + authorization_list */ }
// 2. Plain transaction to Permit3: execute permit operations
{ to: permit3.address, data: permit3.interface.encodeFunctionData("permit((uint48,bytes32,address,uint160)[])", [permits]) }
```

<a id="security-considerations"></a>
###  Security Considerations

1. **Infinite Approvals**: The `approve()` function always sets infinite allowances
2. **No Access Control**: `approve()` is publicly callable (there is no caller check; security comes from ERC-7702 authorization)
3. **Atomic Operations**: All operations succeed or the entire transaction reverts
4. **Persistent Delegation**: Each authorization tuple is consumed when it is applied: its nonce must equal the authorizing account's nonce, which is then incremented, so the same tuple cannot be applied again. The delegation it sets is what persists, until a later authorization replaces or clears it, and anyone can call `approve()` on the delegated account in the meantime
5. **Direct Authority**: Permit3's `permit(AllowanceOrTransfer[])` uses the caller as token owner - no signature verification needed

<a id="example-transaction-structure"></a>
## Example ERC-7702 Transaction Structures

### Basic Approval Transaction
```javascript
{
  type: 0x04, // ERC-7702 set-code transaction type (not supported by ethers v5)
  authorization_list: [
    {
      chain_id: 1,
      address: "0x...", // ERC7702TokenApprover contract address
      nonce: 0,
      y_parity: 0,
      r: "0x...",
      s: "0x..."
    }
  ],
  to: userAddress, // User's own address
  data: approver.interface.encodeFunctionData("approve", [
    ["0xA0b8...", "0xdAC1..."], // ERC20 token addresses
    [], // ERC721 collections
    []  // ERC1155 collections
  ])
}
```

### Permit Transaction (sent to Permit3, after the approval)
```javascript
{
  to: permit3.address, // Permit3 itself, not the approver and not the user's address
  data: permit3.interface.encodeFunctionData(
    "permit((uint48,bytes32,address,uint160)[])", // select the overload by its signature key
    [permits]
  )
}
```

The approval and the permit are two transactions, sent in order by the owner.

<a id="integration-with-permit3"></a>
## Integration with Permit3

This contract provides two integration levels with Permit3:

### Level 1: Setup Only (Approval)
After using `approve()`, users can:
1. **Cross-Chain Permits**: Use Permit3's standard permit functionality with signatures
2. **Gasless Transfers**: Transfer tokens without additional approval transactions
3. **Multi-Chain Operations**: Enjoy efficient token operations across multiple chains

### Level 2: Complete Integration (Approval + Permit)
Using `approve()` on the approver and then `permit()` on Permit3 enables:
1. **Signature-Free Operations**: Execute permits without EIP-712 signatures
2. **Two-Step Setup**: One batched approval transaction, then the permit operations
3. **Direct Execution**: Immediate permit operations without separate signing steps
4. **Gas Optimization**: Batch the approvals into one transaction to reduce total gas costs

<a id="error-handling"></a>
## Error Handling

The contract includes specific error types:

### ERC7702TokenApprover Errors
- `NoTokensProvided()`: All three arrays passed to `approve()` are empty
- `ZeroAddress()`: A token address passed to `approve()` is zero
- `ZeroPermit3()`: The constructor was given the zero address

A failing token approval reverts as follows:
- **ERC20**: the approver uses OpenZeppelin's `SafeERC20.forceApprove`. It first tries `approve(PERMIT3, type(uint256).max)` and ignores a failure. On failure it retries with `approve(PERMIT3, 0)` and then `approve(PERMIT3, type(uint256).max)`. If a retried call itself reverts, the revert data is the token's own. If a retried call returns `false` (or any value other than `true`), or the token returns no data and the address has no code, it reverts with `SafeERC20FailedOperation(address token)`.
- **ERC721 and ERC1155**: the approver makes a plain `setApprovalForAll(PERMIT3, true)` call. A revert in the collection bubbles up with the collection's own revert data. An address with no code reverts with empty revert data.

### Permit3 Errors (when calling Permit3's `permit(AllowanceOrTransfer[])` directly)
- `AllowanceLocked(owner, tokenKey, spender)`: the (token, spender) pair is locked, or a transfer goes to a locked recipient
- `AllowanceExpired(uint48 expiration)`: Permit operation on expired allowance

<a id="gas-considerations"></a>
## Gas Considerations

### Approval Operations
- **Linear Scaling**: Gas cost scales linearly with number of tokens (~24k gas per token)
- **Efficiency**: Batch processing is more efficient than individual approvals

### Permit Operations  
- **No Signature Overhead**: Eliminates gas costs for signature verification
- **Direct Execution**: ~20-30k gas savings per permit operation vs signed permits
- **Operation Dependent**: Gas varies by permit type (transfer vs allowance modification)

### Combined Operations
- **Transaction Overhead**: One approval transaction for all tokens instead of one per token
- **Optimal Pattern**: Batched approval first, then the permit transaction
