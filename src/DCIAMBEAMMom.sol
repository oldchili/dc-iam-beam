// SPDX-License-Identifier: AGPL-3.0-or-later
// Unaudited. Follows SPBEAMMom.
pragma solidity 0.8.24;

interface AuthorityLike {
    function canCall(address src, address dst, bytes4 sig) external view returns (bool);
}

interface BEAMLike {
    function file(bytes32 what, uint256 data) external;
}

/// @title  DC-IAM BEAM Mom
/// @notice Halts the BEAM without the GSM delay. It cannot resume it.
/// @dev    Halting stops the operator only. The DC-IAM keeps raising ceilings under its last settings: use
///         `LineMom.wipe` to stop new debt.
contract DCIAMBEAMMom {
    address public owner;
    address public authority;

    event SetOwner(address indexed owner);
    event SetAuthority(address indexed authority);
    event Halt(address indexed beam);

    modifier onlyOwner() { require(msg.sender == owner, "DCIAMBEAMMom/not-owner"); _; }
    modifier auth() { require(_isAuthorized(msg.sender, msg.sig), "DCIAMBEAMMom/not-authorized"); _; }

    constructor() {
        owner = msg.sender;
        emit SetOwner(msg.sender);
    }

    function setOwner(address owner_) external onlyOwner { owner = owner_; emit SetOwner(owner_); }
    function setAuthority(address authority_) external onlyOwner { authority = authority_; emit SetAuthority(authority_); }

    function _isAuthorized(address src, bytes4 sig) internal view returns (bool) {
        if (src == owner || src == address(this)) return true;
        if (authority == address(0)) return false;
        return AuthorityLike(authority).canCall(src, address(this), sig);
    }

    function halt(address beam) external auth {
        BEAMLike(beam).file("bad", 1);
        emit Halt(beam);
    }
}
