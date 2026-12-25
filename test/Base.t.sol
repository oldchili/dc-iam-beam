// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DCIAMBEAM} from "src/DCIAMBEAM.sol";
import {DCIAMBEAMMom} from "src/DCIAMBEAMMom.sol";

interface VatLike {
    function ilks(bytes32) external view returns (uint256 Art, uint256 rate, uint256 spot, uint256 line, uint256 dust);
    function Line() external view returns (uint256);
    function rely(address) external;
    function init(bytes32) external;
    function file(bytes32, uint256) external;
    function file(bytes32, bytes32, uint256) external;
    function slip(bytes32, address, int256) external;
    function fold(bytes32, address, int256) external;
    function frob(bytes32, address, address, address, int256, int256) external;
}

interface AutoLineLike {
    function ilks(bytes32) external view returns (uint256 line, uint256 gap, uint48 ttl, uint48 last, uint48 lastInc);
    function wards(address) external view returns (uint256);
    function rely(address) external;
    function setIlk(bytes32, uint256, uint256, uint256) external;
    function exec(bytes32) external returns (uint256);
}

interface LineMomLike {
    function file(bytes32, address) external;
    function addIlk(bytes32) external;
    function wipe(bytes32) external returns (uint256);
}

/// @dev Local system built from the original Vat, DssAutoLine and LineMom sources in test/vendor. The test contract
///      plays governance. ETH and WSTETH are listed on the BEAM. ALLOC is in the DC-IAM but never listed.
abstract contract Base is Test {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant RAY = 1e27;
    uint256 internal constant RAD = 1e45;
    uint256 internal constant M   = 1e6 * RAD;

    bytes32 internal constant ETH    = "ETH-A";
    bytes32 internal constant WSTETH = "WSTETH-A";
    bytes32 internal constant ALLOC  = "ALLOCATOR-X";

    uint256 internal constant TAU = 7 days;
    uint256 internal constant TTL = 1 days;
    uint256 internal constant PCT = 12_000;

    // ETH starts with 100M of debt, line 120M, gap 3M. BEAM limits: maxLine 150M, maxGap 6M.
    uint256 internal constant DEBT     = 100 * M;
    uint256 internal constant LINE     = 120 * M;
    uint256 internal constant GAP      = 3 * M;
    uint256 internal constant MAX_LINE = 150 * M;
    uint256 internal constant MAX_GAP  = 6 * M;

    VatLike      internal vat;
    AutoLineLike internal autoLine;
    LineMomLike  internal lineMom;
    DCIAMBEAM    internal beam;
    DCIAMBEAMMom internal mom;

    address internal operator = makeAddr("operator");
    address internal borrower = makeAddr("borrower");

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        vm.roll(1_000_000);

        vat      = VatLike(deployCode("out/Vat.sol/Vat.json"));
        autoLine = AutoLineLike(deployCode("out/DssAutoLine.sol/DssAutoLine.json", abi.encode(address(vat))));
        lineMom  = LineMomLike(deployCode("out/LineMom.sol/LineMom.json", abi.encode(address(vat))));
        beam     = new DCIAMBEAM(address(autoLine));
        mom      = new DCIAMBEAMMom();

        vat.rely(address(autoLine));
        vat.rely(address(lineMom));
        autoLine.rely(address(lineMom));
        lineMom.file("autoLine", address(autoLine));

        _initIlk(ETH);
        _initIlk(WSTETH);
        _initIlk(ALLOC);

        autoLine.rely(address(beam));
        beam.rely(address(mom));
        beam.file("tau", TAU);
        beam.addIlk(ETH,    MAX_LINE, MAX_GAP, TTL, PCT);
        beam.addIlk(WSTETH, MAX_LINE, MAX_GAP, TTL, PCT);
        beam.kiss(operator);
    }

    function _initIlk(bytes32 ilk) internal {
        lineMom.addIlk(ilk);
        vat.init(ilk);
        vat.file(ilk, "spot", 1000 * RAY);
        vat.file("Line", vat.Line() + DEBT);
        vat.file(ilk, "line", DEBT);
        vat.slip(ilk, borrower, int256(1e12 * WAD));
        vm.prank(borrower);
        vat.frob(ilk, borrower, borrower, borrower, int256(1e12 * WAD), int256(DEBT / RAY));
        autoLine.setIlk(ilk, LINE, GAP, TTL);
        autoLine.exec(ilk); // ceiling: 103M, timer started
        vm.roll(block.number + 1);
    }

    /// @dev Positive `dart` borrows, negative repays. [rad]
    function _frob(bytes32 ilk, int256 rad) internal {
        vm.prank(borrower);
        vat.frob(ilk, borrower, borrower, borrower, 0, rad / int256(RAY));
    }

    function _debt(bytes32 ilk) internal view returns (uint256) {
        (uint256 Art, uint256 rate,,,) = vat.ilks(ilk);
        return Art * rate;
    }

    function _ceiling(bytes32 ilk) internal view returns (uint256 line) {
        (,,, line,) = vat.ilks(ilk);
    }

    function _params(bytes32 ilk) internal view returns (uint256 line, uint256 gap, uint256 ttl) {
        (line, gap, ttl,,) = autoLine.ilks(ilk);
    }

    function _set(bytes32 ilk, uint256 line, uint256 gap, uint256 ttl) internal {
        DCIAMBEAM.ParamChange[] memory u = new DCIAMBEAM.ParamChange[](1);
        u[0] = DCIAMBEAM.ParamChange(ilk, line, gap, ttl);
        vm.prank(operator);
        beam.set(u);
    }

    function _setReverts(bytes32 ilk, uint256 line, uint256 gap, uint256 ttl, bytes memory err) internal {
        DCIAMBEAM.ParamChange[] memory u = new DCIAMBEAM.ParamChange[](1);
        u[0] = DCIAMBEAM.ParamChange(ilk, line, gap, ttl);
        vm.prank(operator);
        vm.expectRevert(err);
        beam.set(u);
    }

    function _cut(bytes32 ilk, uint256 line) internal {
        vm.prank(operator);
        beam.cut(ilk, line);
    }

    function _next(uint256 dt) internal {
        vm.warp(block.timestamp + dt);
        vm.roll(block.number + 1);
    }
}
