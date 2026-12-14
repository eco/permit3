// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import { IPermit3 } from "./interfaces/IPermit3.sol";
import { MerkleProof } from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

import { MultiTokenPermit } from "./MultiTokenPermit.sol";
import { NonceManager } from "./NonceManager.sol";

/**
 * @title Permit3
 * @notice A cross-chain token approval and transfer system using EIP-712 signatures with merkle proofs
 * @dev Key features and components:
 * 1. Cross-chain Compatibility: Single signature can authorize operations across multiple chains
 * 2. Batched Operations: Process multiple token approvals and transfers in one transaction
 * 3. Flexible Nonce System: Non-sequential nonces for concurrent operations and gas optimization
 * 4. Time-bound Approvals: Permissions can be set to expire automatically
 * 5. EIP-712 Typed Signatures: Enhanced security through structured data signing
 * 6. Merkle Proofs: Optimized proof structure for cross-chain verification
 */
contract Permit3 is IPermit3, MultiTokenPermit, NonceManager {
    /**
     * @dev Type hash for one chain's permits, used by hashChainPermits to build a leaf of the signed merkle tree.
     * The type string declares the nested AllowanceOrTransfer struct, but hashChainPermits hashes each element
     * without its type hash, so the leaf is not EIP-712 hashStruct(ChainPermits). See hashChainPermits.
     */
    bytes32 public constant CHAIN_PERMITS_TYPEHASH = keccak256(
        "ChainPermits(uint64 chainId,AllowanceOrTransfer[] permits)AllowanceOrTransfer(uint48 modeOrExpiration,bytes32 tokenKey,address account,uint160 amountDelta)"
    );

    /**
     * @dev EIP-712 typehash for the primary permit signature
     * Binds owner, deadline, and permit data hash for signature verification
     */
    bytes32 public constant SIGNED_PERMIT3_TYPEHASH =
        keccak256("Permit3(address owner,bytes32 salt,uint48 deadline,uint48 timestamp,bytes32 merkleRoot)");

    // Constants for witness type hash strings
    string public constant PERMIT_WITNESS_TYPEHASH_STUB =
        "PermitWitness(address owner,bytes32 salt,uint48 deadline,uint48 timestamp,bytes32 merkleRoot,";

    /**
     * @dev Sets up EIP-712 domain separator with protocol identifiers
     * @notice Establishes the contract's domain for typed data signing
     */
    constructor() NonceManager("Permit3", "1") { }

    /**
     * @dev Hash of one chain's permits: a leaf of the merkle tree whose root the owner signs
     * @dev keccak256(abi.encode(CHAIN_PERMITS_TYPEHASH, chainId, keccak256(abi.encodePacked(h_0, ..., h_n-1))))
     *      with h_i = keccak256(abi.encode(modeOrExpiration, tokenKey, account, amountDelta)). This is not
     *      EIP-712 hashStruct(ChainPermits): EIP-712 would hash each element as hashStruct(AllowanceOrTransfer),
     *      which starts with the element's type hash. A standard EIP-712 library gives a different leaf, so
     *      off-chain code must call this function or reproduce this exact encoding.
     * @param chainPermits Chain-specific permit data
     * @return bytes32 Leaf hash of the chain's permits
     */
    function hashChainPermits(
        ChainPermits memory chainPermits
    ) public pure returns (bytes32) {
        uint256 permitsLength = chainPermits.permits.length;
        bytes32[] memory permitHashes = new bytes32[](permitsLength);

        for (uint256 i = 0; i < permitsLength; i++) {
            permitHashes[i] = keccak256(
                abi.encode(
                    chainPermits.permits[i].modeOrExpiration,
                    chainPermits.permits[i].tokenKey,
                    chainPermits.permits[i].account,
                    chainPermits.permits[i].amountDelta
                )
            );
        }

        return keccak256(
            abi.encode(CHAIN_PERMITS_TYPEHASH, chainPermits.chainId, keccak256(abi.encodePacked(permitHashes)))
        );
    }

    /**
     * @notice Direct permit execution for ERC-7702 integration
     * @dev No signature verification - caller must be the token owner
     * @param permits Array of permit operations to execute on current chain
     */
    function permit(
        AllowanceOrTransfer[] memory permits
    ) external {
        if (permits.length == 0) {
            revert EmptyArray();
        }

        ChainPermits memory chainPermits = ChainPermits({ chainId: uint64(block.chainid), permits: permits });
        _processChainPermits(msg.sender, uint48(block.timestamp), chainPermits);
    }

    /**
     * @notice Process token approvals for a single chain
     * @dev Core permit processing function for single-chain operations
     * @param owner The token owner authorizing the permits
     * @param salt Unique value for replay protection and nonce management
     * @param deadline Timestamp limiting signature validity for security
     * @param timestamp Timestamp of the permit
     * @param permits Array of permit operations to execute
     * @param signature EIP-712 signature authorizing all permits in the batch
     */
    function permit(
        address owner,
        bytes32 salt,
        uint48 deadline,
        uint48 timestamp,
        AllowanceOrTransfer[] calldata permits,
        bytes calldata signature
    ) external {
        if (block.timestamp > deadline) {
            revert SignatureExpired(deadline, uint48(block.timestamp));
        }

        if (permits.length == 0) {
            revert EmptyArray();
        }

        ChainPermits memory chainPermits = ChainPermits({ chainId: uint64(block.chainid), permits: permits });

        bytes32 signedHash = keccak256(
            abi.encode(SIGNED_PERMIT3_TYPEHASH, owner, salt, deadline, timestamp, hashChainPermits(chainPermits))
        );

        _useNonce(owner, salt);
        _verifySignature(owner, signedHash, signature);
        _processChainPermits(owner, timestamp, chainPermits);
    }

    // Helper struct to avoid stack-too-deep errors
    struct PermitParams {
        address owner;
        bytes32 salt;
        uint48 deadline;
        uint48 timestamp;
        bytes32 currentChainHash;
        bytes32 merkleRoot;
    }

    /**
     * @notice Process token approvals across multiple chains using Merkle Tree verification
     * @dev Verifies the current chain's permits are part of a larger cross-chain batch
     * @param owner Token owner authorizing the operations
     * @param salt Unique salt for replay protection and nonce management
     * @param deadline Signature expiration timestamp for security
     * @param timestamp Block timestamp when the permit was created
     * @param permits Chain-specific permit operations to execute on current chain
     * @param proof Merkle proof array proving permits belong to the signed batch
     * @param signature EIP-712 signature covering the entire cross-chain batch via merkle root
     */
    function permit(
        address owner,
        bytes32 salt,
        uint48 deadline,
        uint48 timestamp,
        ChainPermits calldata permits,
        bytes32[] calldata proof,
        bytes calldata signature
    ) external {
        if (block.timestamp > deadline) {
            revert SignatureExpired(deadline, uint48(block.timestamp));
        }
        if (permits.chainId != uint64(block.chainid)) {
            revert WrongChainId(uint64(block.chainid), permits.chainId);
        }

        // Use a struct to avoid stack-too-deep errors
        PermitParams memory params;
        params.owner = owner;
        params.salt = salt;
        params.deadline = deadline;
        params.timestamp = timestamp;

        // Hash current chain's permits
        params.currentChainHash = hashChainPermits(permits);

        // Calculate the merkle root from the proof components
        // processProof performs validation internally and provides granular error messages
        params.merkleRoot = MerkleProof.processProof(proof, params.currentChainHash);

        // Verify signature with merkle root
        bytes32 signedHash = keccak256(
            abi.encode(
                SIGNED_PERMIT3_TYPEHASH, params.owner, params.salt, params.deadline, params.timestamp, params.merkleRoot
            )
        );

        _useNonce(owner, salt);
        _verifySignature(params.owner, signedHash, signature);
        _processChainPermits(params.owner, params.timestamp, permits);
    }

    /**
     * @notice Process token approvals with witness data for single chain operations
     * @dev Handles permitWitnessTransferFrom operations with dynamic witness data
     * @param owner The token owner authorizing the permits
     * @param salt Unique salt for replay protection
     * @param deadline Timestamp limiting signature validity for security
     * @param timestamp Timestamp of the permit
     * @param permits Array of permit operations to execute
     * @param witness Additional data to include in signature verification
     * @param witnessTypeString EIP-712 type definition for witness data
     * @param signature EIP-712 signature authorizing all permits with witness
     */
    function permitWitness(
        address owner,
        bytes32 salt,
        uint48 deadline,
        uint48 timestamp,
        AllowanceOrTransfer[] calldata permits,
        bytes32 witness,
        string calldata witnessTypeString,
        bytes calldata signature
    ) external {
        if (block.timestamp > deadline) {
            revert SignatureExpired(deadline, uint48(block.timestamp));
        }

        if (permits.length == 0) {
            revert EmptyArray();
        }

        ChainPermits memory chainPermits = ChainPermits({ chainId: uint64(block.chainid), permits: permits });

        // Validate witness type string format
        _validateWitnessTypeString(witnessTypeString);

        // Get hash of permits data
        bytes32 permitDataHash = hashChainPermits(chainPermits);

        // Compute witness-specific typehash and signed hash
        bytes32 typeHash = _getWitnessTypeHash(witnessTypeString);
        bytes32 signedHash = keccak256(abi.encode(typeHash, owner, salt, deadline, timestamp, permitDataHash, witness));

        _useNonce(owner, salt);
        _verifySignature(owner, signedHash, signature);
        _processChainPermits(owner, timestamp, chainPermits);
    }

    // Helper struct to avoid stack-too-deep errors
    struct WitnessParams {
        address owner;
        bytes32 salt;
        uint48 deadline;
        uint48 timestamp;
        bytes32 witness;
        bytes32 currentChainHash;
        bytes32 merkleRoot;
    }

    /**
     * @notice Process permit with additional witness data for cross-chain operations
     * @dev Combines cross-chain merkle verification with custom witness data in signature
     * @param owner Token owner address authorizing the operations
     * @param salt Unique salt for replay protection and nonce management
     * @param deadline Signature expiration timestamp for security
     * @param timestamp Block timestamp when the permit was created
     * @param permits Chain-specific permit operations to execute on current chain
     * @param proof Merkle proof array proving permits belong to the signed batch
     * @param witness Additional 32-byte data to include in signature verification
     * @param witnessTypeString EIP-712 type definition string for the witness data structure
     * @param signature EIP-712 signature authorizing the batch including witness data
     */
    function permitWitness(
        address owner,
        bytes32 salt,
        uint48 deadline,
        uint48 timestamp,
        ChainPermits calldata permits,
        bytes32[] calldata proof,
        bytes32 witness,
        string calldata witnessTypeString,
        bytes calldata signature
    ) external {
        if (block.timestamp > deadline) {
            revert SignatureExpired(deadline, uint48(block.timestamp));
        }
        if (permits.chainId != uint64(block.chainid)) {
            revert WrongChainId(uint64(block.chainid), permits.chainId);
        }

        // Validate witness type string format
        _validateWitnessTypeString(witnessTypeString);

        // Use a struct to avoid stack-too-deep errors
        WitnessParams memory params;
        params.owner = owner;
        params.salt = salt;
        params.deadline = deadline;
        params.timestamp = timestamp;
        params.witness = witness;

        // Hash current chain's permits
        params.currentChainHash = hashChainPermits(permits);

        // Calculate the merkle root
        // processProof performs validation internally and provides granular error messages
        params.merkleRoot = MerkleProof.processProof(proof, params.currentChainHash);

        // Compute witness-specific typehash and signed hash
        bytes32 typeHash = _getWitnessTypeHash(witnessTypeString);
        bytes32 signedHash = keccak256(
            abi.encode(
                typeHash,
                params.owner,
                params.salt,
                params.deadline,
                params.timestamp,
                params.merkleRoot,
                params.witness
            )
        );

        _useNonce(owner, salt);
        _verifySignature(params.owner, signedHash, signature);
        _processChainPermits(params.owner, params.timestamp, permits);
    }

    /**
     * @dev Core permit processing logic that executes multiple permit operations in a single transaction
     * @dev Internal function that handles both direct permits and signature-verified permits
     * @param owner Token owner authorizing the operations
     * @param timestamp Signed timestamp of the permit (block.timestamp for the owner's direct call)
     * @param chainPermits Bundle of permit operations to process on the current chain
     * @notice Handles multiple types of operations based on modeOrExpiration value:
     *         - 0: Immediate ERC20 transfer mode - transfers ERC20 tokens directly without approval
     *         - 1: Decrease allowance mode - reduces existing allowance by specified amount
     *         - 2: Lock allowance mode - sets allowance to locked state preventing usage
     *         - 3: Unlock allowance mode - removes lock from previously locked allowance
     *         - >3: Increase allowance mode - adds to allowance with expiration timestamp
     * @notice A locked (token, account) slot rejects every operation on it, and every TransferERC20 operation to
     *         `account`, until the owner's own call unlocks it. Handles MAX_ALLOWANCE for infinite approvals
     */
    function _processChainPermits(
        address owner,
        uint48 timestamp,
        ChainPermits memory chainPermits
    ) internal {
        uint256 permitsLength = chainPermits.permits.length;
        for (uint256 i = 0; i < permitsLength; i++) {
            AllowanceOrTransfer memory p = chainPermits.permits[i];

            if (p.modeOrExpiration == uint48(PermitType.TransferERC20)) {
                // Extract address from tokenKey for transfer
                require(uint256(p.tokenKey) >> 160 == 0, InvalidTokenKeyForTransfer());

                address token = address(uint160(uint256(p.tokenKey)));

                // Gate every TransferERC20 operation (signed, or sent directly by the owner) with the allowance
                // lock (Cantina 3.1.2). The recipient (p.account) is the only counterparty the owner commits to,
                // so lockdown(token, recipient) blocks transfers to that recipient: it writes the same
                // owner -> tokenKey -> recipient slot read here. A transfer to any other recipient is not blocked.
                if (allowances[owner][p.tokenKey][p.account].expiration == LOCKED_ALLOWANCE) {
                    revert AllowanceLocked(owner, p.tokenKey, p.account);
                }

                _transferFrom(owner, p.account, p.amountDelta, token);
            } else {
                _processAllowanceOperation(owner, timestamp, p);
            }
        }
    }

    /**
     * @dev Processes allowance-related operations for a single permit
     * @param owner Token owner authorizing the operation
     * @param timestamp Signed timestamp of the permit (block.timestamp for the owner's direct call)
     * @param p The permit operation to process
     */
    function _processAllowanceOperation(
        address owner,
        uint48 timestamp,
        AllowanceOrTransfer memory p
    ) private {
        // Validate tokenKey is not zero
        if (p.tokenKey == bytes32(0)) {
            revert ZeroToken();
        }

        if (p.account == address(0)) {
            revert ZeroAccount();
        }

        // The timestamp is the time of signing, so a timestamp later than block.timestamp is never stored
        // (Cantina 3.2.1). Increase (stores it) and Unlock revert; nothing is consumed, so the signature can be
        // retried once block.timestamp reaches it. Unlock no longer compares the timestamp (only the owner's own
        // call lifts a lock) and the owner's direct call always carries block.timestamp, so the Unlock revert can
        // only delay a signed Unlock the owner submits itself; it is kept so this rule does not depend on the
        // unlock rule. Lock stores block.timestamp instead, so an emergency Lock signed on a clock that runs ahead
        // of the chain still lands. Decrease neither stores nor compares the timestamp. TransferERC20 does not
        // reach this function.
        if (block.timestamp < timestamp) {
            if (p.modeOrExpiration == uint48(PermitType.Lock)) {
                timestamp = uint48(block.timestamp);
            } else if (p.modeOrExpiration != uint48(PermitType.Decrease)) {
                revert InvalidTimestamp(timestamp, uint48(block.timestamp));
            }
        }

        Allowance memory allowed = allowances[owner][p.tokenKey][p.account];

        // Validate lock status before processing
        _validateLockStatus(owner, p, allowed, p.modeOrExpiration);

        // Process the operation based on its type
        if (p.modeOrExpiration == uint48(PermitType.Decrease)) {
            _decreaseAllowance(allowed, p.amountDelta);
        } else if (p.modeOrExpiration == uint48(PermitType.Lock)) {
            _lockAllowance(allowed, timestamp);
        } else if (p.modeOrExpiration == uint48(PermitType.Unlock)) {
            _unlockAllowance(allowed);
        } else {
            _processIncreaseOrUpdate(allowed, p, timestamp);
        }

        // Check if tokenKey represents a clean address (upper 96 bits are zero)
        // If yes, emit the regular Permit event from IPermit, otherwise emit the multi-token PermitMultiToken event
        if (uint256(p.tokenKey) >> 160 == 0) {
            // It's a clean address, emit regular Permit event for ERC20/collection-wide
            emit Permit(
                owner, address(uint160(uint256(p.tokenKey))), p.account, allowed.amount, allowed.expiration, timestamp
            );
        } else {
            // It's a hash (NFT with tokenId), emit multi-token PermitMultiToken event with tokenKey
            emit PermitMultiToken(owner, p.tokenKey, p.account, allowed.amount, allowed.expiration, timestamp);
        }

        allowances[owner][p.tokenKey][p.account] = allowed;
    }

    /**
     * @dev Validates if an operation can proceed based on lock status
     * @dev A locked allowance rejects every operation except an Unlock in a call sent by the owner itself
     *      (msg.sender == owner). A relayed signature never lifts a lock, whatever its timestamp: the contract
     *      cannot tell an Unlock signed after the lock from one the owner was tricked into signing before it
     *      and dating ahead of it.
     * @param owner Token owner
     * @param p Permit operation being processed
     * @param allowed Current allowance state
     * @param operationType Type of operation being performed
     */
    function _validateLockStatus(
        address owner,
        AllowanceOrTransfer memory p,
        Allowance memory allowed,
        uint48 operationType
    ) private view {
        if (allowed.expiration == LOCKED_ALLOWANCE) {
            if (operationType != uint48(PermitType.Unlock) || msg.sender != owner) {
                revert AllowanceLocked(owner, p.tokenKey, p.account);
            }
        }
    }

    /**
     * @dev Decreases an allowance, handling MAX_ALLOWANCE cases
     * @param allowed Current allowance to modify
     * @param amountDelta Amount to decrease by
     */
    function _decreaseAllowance(
        Allowance memory allowed,
        uint160 amountDelta
    ) private pure {
        if (allowed.amount != MAX_ALLOWANCE || amountDelta == MAX_ALLOWANCE) {
            allowed.amount = amountDelta > allowed.amount ? 0 : allowed.amount - amountDelta;
        }
    }

    /**
     * @dev Locks an allowance to prevent further usage
     * @param allowed Allowance to lock
     * @param timestamp Current timestamp for lock tracking
     */
    function _lockAllowance(
        Allowance memory allowed,
        uint48 timestamp
    ) private pure {
        allowed.amount = 0;
        allowed.expiration = LOCKED_ALLOWANCE;
        allowed.timestamp = timestamp;
    }

    /**
     * @dev Unlocks a previously locked allowance. The expiration and the stored timestamp are both reset, so the
     *      unlocked slot behaves like one that was never used: an Increase dated before the lock then sets its own
     *      expiration instead of being ordered against the lock's timestamp.
     * @param allowed Allowance to unlock
     */
    function _unlockAllowance(
        Allowance memory allowed
    ) private pure {
        if (allowed.expiration == LOCKED_ALLOWANCE) {
            allowed.expiration = 0;
            allowed.timestamp = 0;
        }
    }

    /**
     * @dev Processes increase operations and updates expiration/timestamp
     * @param allowed Current allowance to modify
     * @param p Permit operation containing new values
     * @param timestamp Current timestamp
     */
    function _processIncreaseOrUpdate(
        Allowance memory allowed,
        AllowanceOrTransfer memory p,
        uint48 timestamp
    ) private pure {
        // Handle amount increase if specified
        if (p.amountDelta > 0) {
            if (allowed.amount != MAX_ALLOWANCE) {
                if (p.amountDelta == MAX_ALLOWANCE) {
                    allowed.amount = MAX_ALLOWANCE;
                } else {
                    allowed.amount += p.amountDelta;
                }
            }
        }

        // Update expiration and timestamp based on precedence rules
        if (timestamp > allowed.timestamp) {
            allowed.expiration = p.modeOrExpiration;
            allowed.timestamp = timestamp;
        } else if (timestamp == allowed.timestamp && p.modeOrExpiration > allowed.expiration) {
            allowed.expiration = p.modeOrExpiration;
        }
    }

    /**
     * @dev Validates that a witness type string is properly formatted for EIP-712 compliance
     * @dev Internal function used by both permitWitness variants
     * @param witnessTypeString The EIP-712 type string to validate (e.g., "CustomData(uint256 value)")
     * @notice This function ensures proper EIP-712 formatting by checking:
     *         - The string is not empty (length > 0)
     *         - The string ends with a closing parenthesis ')' for valid type definition
     * @notice Reverts with InvalidWitnessTypeString() if any validation fails
     */
    function _validateWitnessTypeString(
        string calldata witnessTypeString
    ) internal pure {
        // Validate minimum length
        if (bytes(witnessTypeString).length == 0) {
            revert InvalidWitnessTypeString(witnessTypeString);
        }

        // Validate proper ending with closing parenthesis
        uint256 witnessTypeStringLength = bytes(witnessTypeString).length;
        if (bytes(witnessTypeString)[witnessTypeStringLength - 1] != ")") {
            revert InvalidWitnessTypeString(witnessTypeString);
        }
    }

    /**
     * @dev Constructs a complete witness type hash from type string and stub for EIP-712
     * @dev Internal function that builds the full EIP-712 type string before hashing
     * @param witnessTypeString The EIP-712 witness type string suffix to append (e.g., "CustomData(uint256 value)")
     * @return typeHash The keccak256 hash of the complete EIP-712 type string
     * @notice Combines PERMIT_WITNESS_TYPEHASH_STUB with witnessTypeString to create the full type definition
     * @notice Example: stub + "CustomData(uint256 value)" becomes complete EIP-712 type string
     */
    function _getWitnessTypeHash(
        string calldata witnessTypeString
    ) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(PERMIT_WITNESS_TYPEHASH_STUB, witnessTypeString));
    }
}
