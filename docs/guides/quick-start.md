<a id="quick-start-top"></a>
# Permit3 Quick Start Guide


This guide will help you quickly integrate Permit3 into your application, enabling cross-chain token approvals and transfers with witness functionality.

<a id="prerequisites"></a>
## 📋 Prerequisites

- An Ethereum development environment (Hardhat, Foundry, etc.)
- Basic understanding of EIP-712 signatures
- Familiarity with ERC20 tokens
- Access to the Permit3 contract address on your target chain(s)

<a id="installation"></a>
## Installation

### Using npm

```bash
npm install @permit3/contracts
```

### Using Foundry

```bash
forge install username/permit3
```

<a id="basic-integration"></a>
## 🔌 Basic Integration

### 1️⃣  Initialize Permit3 Interface

```solidity
// Existing contracts integrated with Permit2 can work with Permit3 without any changes
IPermit permit = IPermit(PERMIT3_ADDRESS);
permit.transferFrom(from, to, amount, token);

// For Permit3 features
IPermit3 permit3 = IPermit3(PERMIT3_ADDRESS);
```

### 2️⃣  User Setup

Users need to approve Permit3 to spend their tokens (once per token):

```solidity
// User approves Permit3 contract
ERC20(token).approve(PERMIT3_ADDRESS, type(uint256).max);
```

### 3️⃣  Creating and Signing Permits

#### Simple Token Transfer

>**⚠️ WARNING**
>
>The chainId in the domain object must ALWAYS be set to 1, regardless of which chain the permit is for. This is because Permit3 uses a >universal signature scheme where permits are signed once with chainId: 1 and can then be used across multiple chains.
>
>The actual chain where the permit will be executed is specified separately in the permit data itself (e.g., in chainPermits.chainId), >NOT in the EIP-712 domain. Changing the domain chainId from 1 will cause signature verification to fail.

```javascript
// JavaScript (ethers.js)
// signer: the owner's ethers Signer, connected to the chain the permit runs on
const domain = {
    name: 'Permit3',
    version: '1',
    chainId: 1, // ALWAYS 1 (CROSS_CHAIN_ID) for cross-chain compatibility
    verifyingContract: permit3Address
};

const permit = {
    modeOrExpiration: 0, // TransferERC20 mode
    tokenKey: ethers.utils.hexZeroPad(tokenAddress, 32), // an ERC-20's key: its address, left-padded to 32 bytes
    account: recipientAddress,
    amountDelta: ethers.utils.parseUnits('10', 18) // 10 tokens
};

const chainPermits = {
    chainId: 1, // chainId for network where this permit will be executed (e.g., 1 for Ethereum, 137 for Polygon)
    permits: [permit]
};

// Sign the latest block timestamp: a wall-clock timestamp can be ahead of the chain
const latestBlockTimestamp = (await signer.provider.getBlock('latest')).timestamp;

const permitData = {
    owner: userAddress,
    salt: ethers.utils.randomBytes(32),
    deadline: latestBlockTimestamp + 3600, // 1 hour
    timestamp: latestBlockTimestamp,
    chain: chainPermits
};

const types = {
    Permit3: [
        { name: 'owner', type: 'address' },
        { name: 'salt', type: 'bytes32' },
        { name: 'deadline', type: 'uint48' },
        { name: 'timestamp', type: 'uint48' },
        { name: 'merkleRoot', type: 'bytes32' }
    ]
};

// Calculate the permits hash (a view call on Permit3)
const permitsHash = await permit3.hashChainPermits(chainPermits);

const value = {
    owner: permitData.owner,
    salt: permitData.salt,
    deadline: permitData.deadline,
    timestamp: permitData.timestamp,
    merkleRoot: permitsHash
};

const signature = await signer._signTypedData(domain, types, value);
```

### 4. Executing Permits

```solidity
// In your contract
function executePermit(
    address owner,
    bytes32 salt,
    uint48 deadline,
    uint48 timestamp,
    IPermit3.ChainPermits calldata chainPermits,
    bytes calldata signature
) external {
    permit3.permit(
        owner,
        salt,
        deadline,
        timestamp,
        chainPermits.permits, // the single-chain permit() takes the operations array
        signature
    );
    
    // Now you can use the transferred tokens or the allowance
}
```

<a id="using-witness-functionality"></a>
## Using Witness Functionality

Witness functionality allows you to include arbitrary data in your permits for enhanced verification.

### 1. Define Your Witness Data

```javascript
// Example: Order data as witness
const orderData = {
    orderId: 12345,
    price: ethers.utils.parseUnits('2000', 18),
    expiration: Math.floor(Date.now() / 1000) + 3600
};

// Hash the order data to create witness
const witness = ethers.utils.keccak256(
    ethers.utils.defaultAbiCoder.encode(
        ['uint256', 'uint256', 'uint256'],
        [orderData.orderId, orderData.price, orderData.expiration]
    )
);

// Define witness type string
const witnessTypeString = "OrderData data)OrderData(uint256 orderId,uint256 price,uint256 expiration)";
```

### 2. Sign Witness Permit

```javascript
// Add witness types
const types = {
    // ... previous types
    PermitWitness: [
        { name: 'permitted', type: 'ChainPermits' },
        { name: 'spender', type: 'address' },
        { name: 'salt', type: 'bytes32' },
        { name: 'deadline', type: 'uint48' },
        { name: 'timestamp', type: 'uint48' },
        { name: 'data', type: 'OrderData' }
    ],
    OrderData: [
        { name: 'orderId', type: 'uint256' },
        { name: 'price', type: 'uint256' },
        { name: 'expiration', type: 'uint256' }
    ]
};

// Create and sign witness permit
const witnessValue = {
    permitted: chainPermits,
    spender: userAddress,
    salt: salt,
    deadline: deadline,
    timestamp: timestamp,
    data: orderData
};

const witnessSignature = await signer._signTypedData(domain, types, witnessValue);
```

### 3. Execute Witness Permit

```solidity
function executeWitnessPermit(
    address owner,
    bytes32 salt,
    uint48 deadline,
    uint48 timestamp,
    IPermit3.ChainPermits calldata chainPermits,
    bytes32 witness,
    string calldata witnessTypeString,
    bytes calldata signature,
    OrderData calldata orderData // Your application's data structure
) external {
    // Verify witness matches the order data
    bytes32 expectedWitness = keccak256(abi.encode(
        orderData.orderId,
        orderData.price,
        orderData.expiration
    ));
    
    require(witness == expectedWitness, "Invalid witness data");
    
    // Execute permit with witness
    permit3.permitWitness(
        owner,
        salt,
        deadline,
        timestamp,
        chainPermits.permits, // the single-chain permitWitness() takes the operations array
        witness,
        witnessTypeString,
        signature
    );
    
    // Continue with application logic, using the transferred tokens
    // and the validated order data
}
```

<a id="cross-chain-operations"></a>
## Cross-Chain Operations

Permit3 supports cross-chain operations with a single signature.

### 1. Create Permits for Multiple Chains

```javascript
// Ethereum permits
const ethPermits = {
    chainId: 1, // Ethereum
    permits: [/* permits for Ethereum */]
};

// Arbitrum permits
const arbPermits = {
    chainId: 42161, // Arbitrum
    permits: [/* permits for Arbitrum */]
};

// Optimism permits
const optPermits = {
    chainId: 10, // Optimism
    permits: [/* permits for Optimism */]
};
```

### 2. Generate Merkle Tree

```javascript
// Generate leaf hash for each chain's permits
const ethLeaf = permit3.hashChainPermits(ethPermits);
const arbLeaf = permit3.hashChainPermits(arbPermits);
const optLeaf = permit3.hashChainPermits(optPermits);

// Build merkle tree from all leaves
const leaves = [ethLeaf, arbLeaf, optLeaf];

// Simple merkle root calculation (use a library in production)
function buildMerkleRoot(leaves) {
    if (leaves.length === 1) return leaves[0];
    
    const pairs = [];
    for (let i = 0; i < leaves.length; i += 2) {
        const left = leaves[i];
        const right = leaves[i + 1] || leaves[i];
        const [first, second] = left < right ? [left, right] : [right, left];
        pairs.push(keccak256(encode(['bytes32', 'bytes32'], [first, second])));
    }
    return buildMerkleRoot(pairs);
}

const merkleRoot = buildMerkleRoot(leaves);
```

### 3. Sign and Execute on Each Chain

```javascript
// Sign the merkle root
const signature = signPermit3(owner, salt, deadline, timestamp, merkleRoot);

// In ethers v5 the overloaded permit is selected by its signature key: a Contract built from the full
// Permit3 ABI has no bare permit(...). This is the overload that takes a ChainPermits and a Merkle proof.
const PERMIT_WITH_PROOF = "permit(address,bytes32,uint48,uint48,(uint64,(uint48,bytes32,address,uint160)[]),bytes32[],bytes)";

// Generate merkle proofs (use a library in production)
function generateMerkleProof(leaves, targetIndex) {
    // Returns array of sibling hashes
    // In this example with 3 leaves, proofs would be:
    // ethProof: [arbLeaf, hash(optLeaf, optLeaf)]
    // arbProof: [ethLeaf, hash(optLeaf, optLeaf)]
    // optProof: [optLeaf, hash(ethLeaf, arbLeaf)]
}

// On Ethereum
const ethProof = {
    permits: ethPermits,
    proof: generateMerkleProof(leaves, 0) // Direct array
};

permit3[PERMIT_WITH_PROOF](owner, salt, deadline, timestamp, ethProof.permits, ethProof.proof, signature);

// On Arbitrum
const arbProof = {
    permits: arbPermits,
    proof: generateMerkleProof(leaves, 1) // Direct array
};

permit3[PERMIT_WITH_PROOF](owner, salt, deadline, timestamp, arbProof.permits, arbProof.proof, signature);

// On Optimism
const optProof = {
    permits: optPermits,
    proof: generateMerkleProof(leaves, 2) // Direct array
};

permit3[PERMIT_WITH_PROOF](owner, salt, deadline, timestamp, optProof.permits, optProof.proof, signature);
```

<a id="common-operations"></a>
## Common Operations

### Setting an Allowance

```javascript
const permitData = {
    modeOrExpiration: Math.floor(Date.now() / 1000) + 86400, // 24 hours expiration
    tokenKey: ethers.utils.hexZeroPad(tokenAddress, 32),
    account: spenderAddress,
    amountDelta: ethers.utils.parseUnits('100', 18) // 100 tokens
};
```

### Decreasing an Allowance

```javascript
const permitData = {
    modeOrExpiration: 1, // Decrease mode
    tokenKey: ethers.utils.hexZeroPad(tokenAddress, 32),
    account: spenderAddress,
    amountDelta: ethers.utils.parseUnits('50', 18) // Decrease by 50 tokens
};
```

### Locking an Account

```javascript
const permitData = {
    modeOrExpiration: 2, // Lock mode
    tokenKey: ethers.utils.hexZeroPad(tokenAddress, 32),
    account: spenderAddress, // The account to lock; the zero address reverts with ZeroAccount
    amountDelta: 0 // Not used for locking
};
```

### Unlocking an Account

Only the owner's own call can unlock. Send the Unlock from the owner's account with `permit3["permit((uint48,bytes32,address,uint160)[])"]([permitData])`. In ethers v5 a Contract built from the full Permit3 ABI exposes the overloaded `permit` only by its signature, so a bare `permit3.permit(...)` is `undefined`. A signed Unlock submitted by anyone else cannot lift the lock: it reverts with `AllowanceLocked`, or with `InvalidTimestamp` while its signed timestamp is later than `block.timestamp`.

```javascript
const permitData = {
    modeOrExpiration: 3, // Unlock mode
    tokenKey: ethers.utils.hexZeroPad(tokenAddress, 32),
    account: spenderAddress, // The account to unlock
    amountDelta: 0 // Not used for unlocking
};
```

<a id="best-practices"></a>
## Best Practices

1. **Use Unique Salts**: Generate cryptographically secure random values for salts
2. **Set Reasonable Deadlines**: Keep signature validity periods as short as practical
3. **Validate Chain IDs**: Always verify chain IDs match when processing cross-chain permits
4. **Handle Expiration**: Check for expired signatures before attempting to process them
5. **Validate Witness Data**: Verify witness data matches expected values before taking action
6. **Monitor Allowances**: Track allowance changes to prevent unexpected behavior
7. **Test Thoroughly**: Test all permit scenarios, including error cases
8. **Gas Optimization**: Batch related operations when possible

<a id="next-steps"></a>
## Next Steps

- Learn about [Witness Functionality](../concepts/witness-functionality.md) in detail
- Explore the [Architecture](../concepts/architecture.md) of Permit3
- Check out the complete [API Reference](../api/api-reference.md)
- See [Examples](../examples/README.md) for common implementation patterns

<a id="troubleshooting"></a>
## Troubleshooting

### Signature Verification Fails

- Ensure domain parameters (name, version, chainId, verifyingContract) are correct
- Verify the signer is the token owner
- Check salt hasn't been used before
- Ensure deadline is in the future
- Verify chainId matches the current chain

### Cross-Chain Issues

- Ensure hash chaining is correct (order matters)
- Verify each chain's proof contains the correct hashes
- Check chainId matches for each chain
- Ensure the same salt and deadline are used across chains

### Witness Verification Problems

- Verify witness type string is properly formatted (must end with ')')
- Ensure witness data matches expected values
- Check EIP-712 type definitions are consistent across frontend and contracts
