// SPDX-License-Identifier: MIT 
pragma solidity ^0.8.20;

import { IPrimusZKTLS, Attestation } from "@primuslabs/zktls-contracts/src/IPrimusZKTLS.sol";

contract LeanBountyPool {
    address public owner;
    address public primusAddress;
    
    uint256 public feePool;
    bool public isAbolished;

    struct Bounty {
        address publisher;
        uint256 amount;
        string expectedPrefixTrue;
        string expectedPrefixFalse;
        uint256 unlockTime;
        bool isActive;
    }

    mapping(bytes32 => Bounty) public bounties;
    bytes32[] public bountyList;

    event BountyPublished(bytes32 indexed bountyId, address publisher, uint256 amount);
    event BountyClaimed(bytes32 indexed bountyId, address prover, bool isProvedTrue);
    event BountyCancelled(bytes32 indexed bountyId, address publisher);
    event ContractAbolished();

    modifier onlyOwner() {
        require(msg.sender == owner, "Only owner");
        _;
    }

    modifier whenNotAbolished() {
        require(!isAbolished, "Contract abolished");
        _;
    }

    constructor(address _primusAddress) {
        owner = msg.sender;
        primusAddress = _primusAddress;
        isAbolished = false;
    }

    function publishBounty(
        string calldata preamble,
        string calldata userProposition, 
        Attestation calldata checkAttestation
    ) external payable whenNotAbolished {
        require(msg.value > 0, "Zero bounty");

        IPrimusZKTLS(primusAddress).verifyAttestation(checkAttestation);
        string memory extractedData = string(checkAttestation.data);
        
        require(contains(extractedData, '"verification_status":"true"'), "Publish: Syntax check failed");

        string memory expectedDef;
        if (bytes(preamble).length > 0) {
            expectedDef = string(abi.encodePacked("import Mathlib\\\\n", preamble, "\\\\ndef TargetConjecture : Prop :=\\\\n  ", userProposition));
        } else {
            expectedDef = string(abi.encodePacked("import Mathlib\\\\ndef TargetConjecture : Prop :=\\\\n  ", userProposition));
        }
        
        require(contains(extractedData, expectedDef), "Publish: Code prefix mismatch");

        uint256 fee = (msg.value * 3) / 100;
        uint256 bountyAmount = msg.value - fee;
        feePool += fee;

        string memory prefixTrue = string(abi.encodePacked('"original_code":"\\"', expectedDef, '\\\\ntheorem solve : TargetConjecture := by\\\\n  '));
        string memory prefixFalse = string(abi.encodePacked('"original_code":"\\"', expectedDef, '\\\\ntheorem disprove : Not TargetConjecture := by\\\\n  '));

        bytes32 bountyId = keccak256(abi.encodePacked(expectedDef, msg.sender, block.timestamp));
        bountyList.push(bountyId);

        bounties[bountyId] = Bounty({
            publisher: msg.sender,
            amount: bountyAmount,
            expectedPrefixTrue: prefixTrue,
            expectedPrefixFalse: prefixFalse,
            unlockTime: block.timestamp + 1 days,
            isActive: true
        });

        emit BountyPublished(bountyId, msg.sender, bountyAmount);
    }

    function claimBounty(
        bytes32 bountyId,
        Attestation calldata attestation
    ) external whenNotAbolished {
        Bounty storage bounty = bounties[bountyId];
        require(bounty.isActive, "Bounty not active");

        IPrimusZKTLS(primusAddress).verifyAttestation(attestation);
        string memory extractedData = string(attestation.data);

        require(contains(extractedData, '"verification_status":"true"'), "Claim: Proof compilation failed");
        require(contains(extractedData, addressToString(msg.sender)), "Claim: Prover identity missing");

        bool isProvedTrue = contains(extractedData, bounty.expectedPrefixTrue);
        bool isProvedFalse = contains(extractedData, bounty.expectedPrefixFalse);
        require(isProvedTrue || isProvedFalse, "Claim: Prefix match failed");

        bounty.isActive = false;
        
        (bool success, ) = payable(msg.sender).call{value: bounty.amount}("");
        require(success, "Transfer failed");

        emit BountyClaimed(bountyId, msg.sender, isProvedTrue);
    }

    function cancelBounty(bytes32 bountyId) external {
        Bounty storage bounty = bounties[bountyId];
        require(bounty.isActive, "Not active");
        require(msg.sender == bounty.publisher, "Not publisher");
        
        if (!isAbolished) {
            require(block.timestamp >= bounty.unlockTime, "Locked");
        }

        bounty.isActive = false;
        (bool success, ) = payable(msg.sender).call{value: bounty.amount}("");
        require(success);
        emit BountyCancelled(bountyId, msg.sender);
    }

    function abolishContract() external onlyOwner {
        require(!isAbolished);
        isAbolished = true;
        uint256 amountToWithdraw = feePool;
        feePool = 0;
        if (amountToWithdraw > 0) {
            (bool success, ) = payable(owner).call{value: amountToWithdraw}("");
            require(success);
        }
        emit ContractAbolished();
    }

    function withdrawFees() external onlyOwner {
        uint256 amount = feePool;
        require(amount > 0);
        feePool = 0;
        (bool success, ) = payable(owner).call{value: amount}("");
        require(success);
    }

    function getBountiesCount() external view returns (uint256) { return bountyList.length; }

    function getBountiesPage(uint256 offset, uint256 limit) external view returns (bytes32[] memory) {
        uint256 total = bountyList.length;
        if (offset >= total) return new bytes32[](0);
        uint256 end = offset + limit;
        if (end > total) end = total;
        uint256 size = end - offset;
        bytes32[] memory page = new bytes32[](size);
        for (uint256 i = 0; i < size; i++) page[i] = bountyList[total - 1 - offset - i];
        return page;
    }

    function contains(string memory haystack, string memory needle) internal pure returns (bool) {
        bytes memory h = bytes(haystack);
        bytes memory n = bytes(needle);
        if(h.length < n.length) return false;
        bool found = false;
        for (uint i = 0; i <= h.length - n.length; i++) {
            bool flag = true;
            for (uint j = 0; j < n.length; j++) {
                if (h[i + j] != n[j]) { flag = false; break; }
            }
            if (flag) { found = true; break; }
        }
        return found;
    }

    function addressToString(address _addr) internal pure returns(string memory) {
        bytes32 value = bytes32(uint256(uint160(_addr)));
        bytes memory alphabet = "0123456789abcdef";
        bytes memory str = new bytes(42);
        str[0] = '0'; str[1] = 'x';
        for (uint i = 0; i < 20; i++) {
            str[2+i*2] = alphabet[uint8(value[i + 12] >> 4)];
            str[3+i*2] = alphabet[uint8(value[i + 12] & 0x0f)];
        }
        return string(str);
    }
}