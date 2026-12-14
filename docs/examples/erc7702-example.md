<a id="erc7702-example-top"></a>
# ERC-7702 Token Approver Example

<a id="overview"></a>
## Overview

This example demonstrates how to integrate the ERC-7702 Token Approver with Permit3 to create a seamless user experience for batch token approvals and permit operations using Account Abstraction.

The approver exposes `approve(address[] erc20Tokens, address[] erc721Tokens, address[] erc1155Tokens)` and `PERMIT3()`, and nothing else. An EOA that delegates to it approves its tokens to Permit3 in a single transaction. Permit operations are not part of the approver: the owner sends them to Permit3 itself with `permit(AllowanceOrTransfer[])`. `msg.sender` is the owner there, so no signature is needed.

<a id="setup"></a>
## Setup

### Contract Deployment

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {ERC7702TokenApprover} from "../src/modules/ERC7702TokenApprover.sol";
import {IPermit3} from "../src/interfaces/IPermit3.sol";

contract ExampleSetup {
    ERC7702TokenApprover public immutable approver;
    IPermit3 public immutable permit3;
    
    constructor(address _permit3) {
        permit3 = IPermit3(_permit3);
        approver = new ERC7702TokenApprover(_permit3);
    }
    
    function getApproverAddress() external view returns (address) {
        return address(approver);
    }
}
```

<a id="authorization-and-transaction-type"></a>
## EIP-7702 Authorization and Transaction Type

The Permit3 calls in this example use ethers v5. ethers v5 can build and sign the authorization, but it cannot build or send the set-code transaction that carries it:

- **The authorization (ethers v5 can sign it).** An authorization is the tuple `[chain_id, address, nonce, y_parity, r, s]`. Its signature is over the 32-byte digest `keccak256(0x05 || rlp([chain_id, address, nonce]))` (`0x05` is EIP-7702's `MAGIC` byte). It is not EIP-712 typed data. ethers v5 can sign that digest with a local key (`SigningKey.signDigest`), as `signAuthorization` below does. `address` is the approver. `chain_id` is the chain, or `0` for any chain. `nonce` is the authorizing account's nonce, and it must be the account nonce plus 1 when that account also sends the transaction (the sender's nonce is incremented before the authorization list is processed).
- **The transaction (needs another client).** An authorization travels in a set-code transaction, type `0x04`, in its `authorization_list`. ethers v5 cannot serialize transaction type 4, so it cannot build or send one, and `wallet.sendTransaction` under ethers v5 fails for it. Use a client that supports EIP-7702 for that one transaction: viem 2.24.0 or later, or ethers v6 6.14.0 or later.

The delegation persists after the transaction: the EOA keeps pointing at the approver until a later authorization replaces it (a later authorization to the zero address clears it). It is not scoped to one transaction. The permit transaction in this example is an ordinary transaction, so ethers v5 can send it.

A concrete approval transaction with viem (2.24.0 or later), signing and sending as the same local account:

```javascript
import { createWalletClient, encodeFunctionData, http, parseAbi } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { mainnet } from 'viem/chains';

const eoa = privateKeyToAccount(PRIVATE_KEY); // viem signs authorizations for local accounts
const walletClient = createWalletClient({ account: eoa, chain: mainnet, transport: http(RPC_URL) });
const APPROVER_ABI = parseAbi(['function approve(address[] erc20Tokens, address[] erc721Tokens, address[] erc1155Tokens)']);

async function approveWithERC7702(tokens) {
    // The EOA also sends the transaction, so the authorization is signed over nonce + 1
    const authorization = await walletClient.signAuthorization({
        contractAddress: ERC7702_APPROVER_ADDRESS,
        executor: 'self'
    });

    return walletClient.sendTransaction({
        authorizationList: [authorization],
        to: eoa.address,
        data: encodeFunctionData({ abi: APPROVER_ABI, functionName: 'approve', args: [tokens, [], []] })
    });
}
```

In the snippets below, `sendSetCodeTransaction(tx)` stands for sending a type-4 transaction with such a client.

<a id="basic-usage"></a>
## Basic Usage

### Single Token Approval

```javascript
// 1. Prepare token addresses
const tokens = [
    "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", // USDC
];

// 2. Create ERC-7702 authorization, signed over keccak256(0x05 || rlp([chainId, address, nonce])), not EIP-712
const authorization = {
    chainId: 1,
    address: ERC7702_APPROVER_ADDRESS,
    nonce: userNonce + 1, // the EOA's nonce, plus 1 because the EOA sends the transaction itself
    // Signature components from the authorizing account
    yParity: signature.yParity,
    r: signature.r,
    s: signature.s
};

// 3. Create the set-code transaction
const transaction = {
    type: 0x04, // ERC-7702 transaction type (not supported by ethers v5)
    authorizationList: [authorization],
    to: userAddress, // User's own address
    // approve(erc20Tokens, erc721Tokens, erc1155Tokens): ERC20 tokens only here
    data: approver.interface.encodeFunctionData("approve", [tokens, [], []]),
    gasLimit: 100000,
    // ... other fields
};

// 4. Submit with a client that supports transaction type 0x04 (see above); ethers v5 cannot send it
const txHash = await sendSetCodeTransaction(transaction);
```

### Multiple Token Approval + Permit Execution

```javascript
// Batch approve multiple tokens AND execute permit operations
const tokens = [
    "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", // USDC
    "0xdAC17F958D2ee523a2206206994597C13D831ec7", // USDT
    "0x6B175474E89094C44Da98b954EedeAC495271d0F", // DAI
];

const permits = [
    {
        modeOrExpiration: Math.floor(Date.now() / 1000) + 86400, // Expiration timestamp: 24 hours from now
        tokenKey: ethers.utils.hexZeroPad("0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", 32),
        account: spenderAddress,
        amountDelta: ethers.utils.parseUnits("1000", 6) // 1000 USDC
    }
];

// Transaction 1: ERC-7702 (type 0x04) transaction that approves the tokens (ERC20 tokens only here)
const approveTransaction = {
    type: 0x04,
    authorizationList: [authorization],
    to: userAddress,
    data: approver.interface.encodeFunctionData("approve", [tokens, [], []]),
    gasLimit: 50000 + (tokens.length * 24000),
};

// Transaction 2: the permit operations go to Permit3 itself, sent by the owner (no signature needed).
// The approver has no permit function. The full Permit3 ABI has several permit overloads, so use the signature key.
const permitTransaction = {
    to: permit3.address,
    data: permit3.interface.encodeFunctionData("permit((uint48,bytes32,address,uint160)[])", [permits]),
    gasLimit: 50000 + (permits.length * 25000),
};

await sendSetCodeTransaction(approveTransaction); // needs an EIP-7702 capable client
await wallet.sendTransaction(permitTransaction); // ordinary transaction: ethers v5 is fine
```

<a id="advanced-integration"></a>
## Advanced Integration

### DApp Integration Pattern

```javascript
class ERC7702PermitManager {
    constructor(permit3Address, approverAddress) {
        this.permit3 = new ethers.Contract(permit3Address, PERMIT3_ABI, provider);
        this.approver = new ethers.Contract(approverAddress, APPROVER_ABI, provider);
    }
    
    async batchApproveAndPermit(signer, tokens, permits) {
        // Two transactions, no signatures needed: an ERC-7702 approval, then the permit call to Permit3
        const { approveTx, permitTx } = await this.createCombinedTransactions(signer, tokens, permits);
        const approveReceipt = await sendSetCodeTransaction(approveTx); // type 0x04: needs an EIP-7702 capable client
        const permitReceipt = await signer.sendTransaction(permitTx); // ordinary transaction
        
        return { approveReceipt, permitReceipt };
    }
    
    async approveOnly(signer, tokens) {
        // ERC-7702 transaction: just approve tokens
        const approvalTx = await this.createApprovalTransaction(signer, tokens);
        const receipt = await sendSetCodeTransaction(approvalTx); // type 0x04: needs an EIP-7702 capable client
        
        return { receipt };
    }
    
    async permitOnly(signer, permits) {
        // Plain transaction to Permit3: just execute permits (requires prior approvals)
        const permitTx = await this.createPermitTransaction(signer, permits);
        const receipt = await signer.sendTransaction(permitTx);
        
        return { receipt };
    }
    
    async createCombinedTransactions(signer, tokens, permits) {
        return {
            approveTx: await this.createApprovalTransaction(signer, tokens),
            permitTx: await this.createPermitTransaction(signer, permits)
        };
    }
    
    async createApprovalTransaction(signer, tokens) {
        const authorization = await this.signAuthorization(signer);
        
        return {
            type: 0x04,
            authorizationList: [authorization],
            to: await signer.getAddress(), // the EOA itself
            // approve(erc20Tokens, erc721Tokens, erc1155Tokens): ERC20 tokens only here
            data: this.approver.interface.encodeFunctionData("approve", [tokens, [], []]),
            gasLimit: 50000 + (tokens.length * 24000),
        };
    }
    
    async createPermitTransaction(signer, permits) {
        // The approver has no permit function: the owner calls Permit3 directly. No authorization is needed.
        return {
            to: this.permit3.address,
            data: this.permit3.interface.encodeFunctionData("permit((uint48,bytes32,address,uint160)[])", [permits]),
            gasLimit: 50000 + (permits.length * 25000),
        };
    }
    
    async signAuthorization(signer) { // signer: an ethers v5 Wallet (a local key)
        // An EIP-7702 authorization is signed over keccak256(0x05 || rlp([chainId, address, nonce])).
        // It is not EIP-712 typed data. Integers are RLP-encoded without leading zeros (zero is the empty string).
        const rlpInt = (n) => ethers.utils.hexlify(ethers.utils.stripZeros(ethers.BigNumber.from(n).toHexString()));
        const chainId = (await provider.getNetwork()).chainId;
        // + 1 because the account also sends the transaction: its nonce is incremented before authorizations are processed
        const nonce = (await provider.getTransactionCount(await signer.getAddress())) + 1;
        
        const digest = ethers.utils.keccak256(ethers.utils.hexConcat([
            '0x05',
            ethers.utils.RLP.encode([rlpInt(chainId), this.approver.address, rlpInt(nonce)])
        ]));
        
        // Signing a raw digest needs the private key of a local Wallet. Browser wallets do not sign raw digests.
        const { r, s, recoveryParam } = signer._signingKey().signDigest(digest);
        return { chainId, address: this.approver.address, nonce, yParity: recoveryParam, r, s };
    }
}
```

### React Hook Integration

```jsx
import { useState, useCallback } from 'react';
import { useAccount, useWalletClient } from 'wagmi';

// Pseudocode: browser wallets decide whether and how to sign EIP-7702 authorizations, and EIP-7702 says an
// application must not expect to be able to request one. `signAuthorization` below stands for the wallet's own
// authorization flow (a signature over keccak256(0x05 || rlp([chainId, address, nonce])), not EIP-712), and the
// transaction must be sent by a client that supports type 0x04.
export function useERC7702Approval() {
    const { address } = useAccount();
    const { data: walletClient } = useWalletClient();
    const [isProcessing, setIsProcessing] = useState(false);
    
    // PERMIT3_ADDRESS, PERMIT3_ABI and APPROVER_ABI come from your app's configuration.
    // The approver's ABI has approve(address[],address[],address[]) and PERMIT3(); permit operations go to Permit3.
    const batchApprove = useCallback(async (tokens) => {
        if (!address || !walletClient) return;
        
        setIsProcessing(true);
        try {
            const authorization = await signAuthorization(address, walletClient);
            
            const transaction = {
                authorizationList: [authorization], // set-code (type 0x04) transaction
                to: address,
                data: encodeFunctionData({
                    abi: APPROVER_ABI,
                    functionName: 'approve',
                    args: [tokens, [], []] // ERC20 tokens, ERC721 tokens, ERC1155 tokens
                }),
                account: address,
            };
            
            const hash = await walletClient.sendTransaction(transaction);
            return hash;
        } finally {
            setIsProcessing(false);
        }
    }, [address, walletClient]);
    
    const executePermit = useCallback(async (permits) => {
        if (!address || !walletClient) return;
        
        setIsProcessing(true);
        try {
            // The owner calls Permit3 directly: msg.sender is the owner, so no signature or authorization is needed
            const transaction = {
                to: PERMIT3_ADDRESS,
                data: encodeFunctionData({
                    abi: PERMIT3_ABI,
                    functionName: 'permit',
                    args: [permits]
                }),
                account: address,
            };
            
            const hash = await walletClient.sendTransaction(transaction);
            return hash;
        } finally {
            setIsProcessing(false);
        }
    }, [address, walletClient]);
    
    const approveAndPermit = useCallback(async (tokens, permits) => {
        // Two transactions: the ERC-7702 approval, then the permit call to Permit3
        const approveHash = await batchApprove(tokens);
        const permitHash = await executePermit(permits);
        return permitHash ?? approveHash;
    }, [batchApprove, executePermit]);
    
    return { batchApprove, executePermit, approveAndPermit, isProcessing };
}
```

<a id="frontend-example"></a>
## Frontend Example

### Complete DApp Integration

```jsx
import React, { useState } from 'react';
import { useERC7702Approval } from './hooks/useERC7702Approval';

function TokenApprovalModal({ tokens, permitOperations, onSuccess }) {
    const { batchApprove, executePermit, approveAndPermit, isProcessing } = useERC7702Approval();
    const [step, setStep] = useState('prepare'); // prepare, processing, success
    const [mode, setMode] = useState('combined'); // 'approve', 'permit', 'combined'
    
    const handleExecute = async () => {
        setStep('processing');
        try {
            let txHash;
            switch (mode) {
                case 'approve':
                    txHash = await batchApprove(tokens.map(t => t.address));
                    break;
                case 'permit':
                    txHash = await executePermit(permitOperations);
                    break;
                case 'combined':
                    txHash = await approveAndPermit(tokens.map(t => t.address), permitOperations);
                    break;
            }
            setStep('success');
            onSuccess(txHash);
        } catch (error) {
            console.error('Operation failed:', error);
            setStep('prepare');
        }
    };
    
    return (
        <div className="approval-modal">
            <h2>🔗 ERC-7702 Operations</h2>
            
            {step === 'prepare' && (
                <div>
                    <div className="mode-selector">
                        <button 
                            className={mode === 'approve' ? 'active' : ''} 
                            onClick={() => setMode('approve')}
                        >
                            Approve Only
                        </button>
                        <button 
                            className={mode === 'permit' ? 'active' : ''} 
                            onClick={() => setMode('permit')}
                        >
                            Permit Only
                        </button>
                        <button 
                            className={mode === 'combined' ? 'active' : ''} 
                            onClick={() => setMode('combined')}
                        >
                            Approve + Permit
                        </button>
                    </div>
                    
                    {(mode === 'approve' || mode === 'combined') && (
                        <div>
                            <p>Approve {tokens.length} tokens for Permit3:</p>
                            <ul>
                                {tokens.map(token => (
                                    <li key={token.address}>
                                        {token.symbol} - Infinite Approval
                                    </li>
                                ))}
                            </ul>
                        </div>
                    )}
                    
                    {(mode === 'permit' || mode === 'combined') && (
                        <div>
                            <p>Execute {permitOperations.length} permit operations:</p>
                            <ul>
                                {permitOperations.map((permit, i) => (
                                    <li key={i}>
                                        {permit.tokenKey} - {permit.amountDelta} allowance
                                    </li>
                                ))}
                            </ul>
                        </div>
                    )}
                    
                    <button onClick={handleExecute}>
                        📝 Execute ERC-7702 Transaction
                    </button>
                </div>
            )}
            
            {step === 'processing' && (
                <div>
                    <div className="spinner" />
                    <p>Processing {mode} operation...</p>
                </div>
            )}
            
            {step === 'success' && (
                <div>
                    <p>✅ Operation completed successfully!</p>
                    {mode === 'approve' && <p>Tokens approved - ready for Permit3!</p>}
                    {mode === 'permit' && <p>Permit operations executed!</p>}
                    {mode === 'combined' && <p>Tokens approved and operations executed!</p>}
                </div>
            )}
        </div>
    );
}

// Usage in main component
function DApp() {
    const [showModal, setShowModal] = useState(false);
    
    const requiredTokens = [
        { address: "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", symbol: "USDC" },
        { address: "0xdAC17F958D2ee523a2206206994597C13D831ec7", symbol: "USDT" },
        { address: "0x6B175474E89094C44Da98b954EedeAC495271d0F", symbol: "DAI" },
    ];
    
    const permitOperations = [
        {
            modeOrExpiration: Math.floor(Date.now() / 1000) + 86400, // Expiration timestamp: 24 hours from now
            tokenKey: ethers.utils.hexZeroPad("0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", 32),
            account: "0x742D35CC6634C0532925A3b8D0c23b881A32A6Ab", // DEX contract
            amountDelta: ethers.utils.parseUnits("1000", 6) // 1000 USDC allowance
        }
    ];
    
    const handleSuccess = (txHash) => {
        console.log('ERC-7702 transaction:', txHash);
        setShowModal(false);
        // Continue with DApp operations
    };
    
    return (
        <div className="dapp">
            <button onClick={() => setShowModal(true)}>
                🚀 Setup Permit3 Integration
            </button>
            
            {showModal && (
                <TokenApprovalModal
                    tokens={requiredTokens}
                    permitOperations={permitOperations}
                    onSuccess={handleSuccess}
                />
            )}
        </div>
    );
}
```

### Error Handling

```javascript
class ERC7702Error extends Error {
    constructor(message, code, details) {
        super(message);
        this.name = 'ERC7702Error';
        this.code = code;
        this.details = details;
    }
}

async function safeERC7702Approval(tokens) {
    try {
        // Validate inputs
        if (!tokens || tokens.length === 0) {
            throw new ERC7702Error(
                'No tokens provided',
                'NO_TOKENS_PROVIDED',
                { tokens }
            );
        }
        
        // Check for duplicate tokens
        const uniqueTokens = [...new Set(tokens)];
        if (uniqueTokens.length !== tokens.length) {
            throw new ERC7702Error(
                'Duplicate tokens detected',
                'DUPLICATE_TOKENS',
                { tokens, uniqueTokens }
            );
        }
        
        // Execute approval
        const txHash = await batchApprove(tokens);
        return txHash;
        
    } catch (error) {
        if (error.code === 'ACTION_REJECTED') {
            throw new ERC7702Error(
                'User rejected authorization',
                'USER_REJECTED',
                { originalError: error }
            );
        }
        
        if (error.code === 'INSUFFICIENT_FUNDS') {
            throw new ERC7702Error(
                'Insufficient gas for approval',
                'INSUFFICIENT_GAS',
                { originalError: error }
            );
        }
        
        // Re-throw unknown errors
        throw error;
    }
}
```

<a id="testing"></a>
## Testing

### Unit Test Example

```javascript
describe('ERC7702 Integration', () => {
    let approver, permit3, mockEOA;
    
    beforeEach(async () => {
        permit3 = await deployPermit3();
        approver = await deployERC7702TokenApprover(permit3.address);
        mockEOA = await deployMockEOA(approver.address);
    });
    
    it('should batch approve multiple tokens', async () => {
        const tokens = [token1.address, token2.address, token3.address];
        
        // Simulate ERC-7702 delegatecall
        await mockEOA.simulateERC7702Approval(tokens);
        
        // Verify approvals
        for (const token of tokens) {
            const allowance = await ERC20(token).allowance(
                mockEOA.address, 
                permit3.address
            );
            expect(allowance).to.equal(ethers.constants.MaxUint256);
        }
    });
    
    it('should revert on empty token array', async () => {
        await expect(
            mockEOA.simulateERC7702Approval([])
        ).to.be.revertedWith('ERC7702 simulation failed');
    });
});
```

