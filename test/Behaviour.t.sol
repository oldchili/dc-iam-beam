// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Base} from "./Base.t.sol";
import {DCIAMBEAMMom} from "src/DCIAMBEAMMom.sol";

contract MockAuthority {
    address internal immutable hat;
    constructor(address hat_) { hat = hat_; }
    function canCall(address src, address, bytes4 sig) external view returns (bool) {
        return src == hat && sig == DCIAMBEAMMom.halt.selector;
    }
}

/// @dev How the BEAM, the DC-IAM, LineMom and the BEAM's Mom act together.
contract BehaviourTest is Base {
    // --- Mom ---

    function testMomHalt() public {
        address hat = address(0x4A7);
        vm.prank(hat);
        vm.expectRevert("DCIAMBEAMMom/not-authorized");
        mom.halt(address(beam));

        mom.setAuthority(address(new MockAuthority(hat)));
        vm.prank(address(0xBAD));
        vm.expectRevert("DCIAMBEAMMom/not-authorized");
        mom.halt(address(beam));

        vm.prank(hat);
        mom.halt(address(beam));
        assertEq(beam.bad(), 1);

        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/module-halted");
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/module-halted");
        beam.cut(ETH, 1);

        // Halting does not stop borrowing: the DC-IAM still raises the ceiling.
        _frob(ETH, int256(3 * M));
        _next(TTL);
        assertEq(autoLine.exec(ETH), 106 * M);

        beam.file("bad", 0);
        _set(ETH, LINE, GAP, TTL);
    }

    function testMomAdmin() public {
        vm.startPrank(address(0xBAD));
        vm.expectRevert("DCIAMBEAMMom/not-owner"); mom.setOwner(address(0xBAD));
        vm.expectRevert("DCIAMBEAMMom/not-owner"); mom.setAuthority(address(0xBAD));
        vm.stopPrank();
        mom.halt(address(beam)); // the owner can halt
        assertEq(beam.bad(), 1);
        mom.setOwner(address(1));
        assertEq(mom.owner(), address(1));
        vm.expectRevert("DCIAMBEAMMom/not-owner");
        mom.setOwner(address(this));
    }

    // --- Emergency wipe ---

    function testOperatorCannotUndoWipe() public {
        lineMom.wipe(ETH);
        assertEq(_ceiling(ETH), 0);
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/ilk-not-in-autoline");
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/ilk-not-in-autoline");
        beam.cut(ETH, 1);
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 0);
    }

    // --- Shutdown and recovery ---

    function testCutToOneStopsBorrowingNotRepaying() public {
        _cut(ETH, 1);
        assertEq(_ceiling(ETH), 1);
        vm.expectRevert("Vat/ceiling-exceeded");
        this.frobExternal(int256(RAD));
        _frob(ETH, -int256(M));
        _next(30 days);
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 1, "stays closed");
        _set(ETH, 100 * M, GAP, TTL);
        assertEq(_ceiling(ETH), 100 * M, "the operator can reopen with set");
    }

    function frobExternal(int256 rad) external { _frob(ETH, rad); }

    /// @dev `exec` lowers the global `Line` with the ceiling, but the debt stays. If `Line` has less spare room than the
    ///      debt left above the cut, borrowing stops in every vault type, not only the one that was cut.
    function testCutBelowDebtUsesGlobalHeadroom() public {
        uint256 snap = vm.snapshotState();
        _cut(ETH, 1);
        vm.expectRevert("Vat/ceiling-exceeded");
        this.frobAlloc(int256(M));

        vm.revertToState(snap);
        vat.file("Line", vat.Line() + DEBT);
        _cut(ETH, 1);
        _frob(ALLOC, int256(M));
    }

    function frobAlloc(int256 rad) external { _frob(ALLOC, rad); }

    function testRepeatedCutsNeverRaise() public {
        uint256 ceiling = _ceiling(ETH);
        for (uint256 i = 0; i < 20; i++) {
            _cut(ETH, ceiling - M);
            assertLe(_ceiling(ETH), ceiling - M);
            ceiling = _ceiling(ETH);
            _next(1);
        }
    }

    // --- Growth rate ---

    /// @dev `set` zeroes the DC-IAM timer, so it allows one increase before `ttl` has passed. `tau` limits how often.
    function testSetAllowsOneEarlyIncrease() public {
        _frob(ETH, int256(3 * M));
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 103 * M, "timer running");
        _set(ETH, LINE, GAP, TTL);
        assertEq(_ceiling(ETH), 106 * M, "raised early");
        _frob(ETH, int256(3 * M));
        _next(1);
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 106 * M, "timer running again");
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/too-early");
    }

    /// @dev A cut also zeroes the timer, so a ceiling lowered by repayments can recover without waiting `ttl`. It still
    ///      cannot pass the cut. This is why the growth bound counts new highs, not every increase.
    function testCutAllowsEarlyRecoveryBelowTheCut() public {
        _cut(ETH, 103 * M - 1);
        _frob(ETH, -int256(50 * M));
        autoLine.exec(ETH);
        _next(1);
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 53 * M);
        _frob(ETH, int256(3 * M));
        _next(1);
        autoLine.exec(ETH);
        assertEq(_ceiling(ETH), 56 * M, "two increases inside ttl");
        assertLt(_ceiling(ETH), 103 * M);
    }

    /// @dev Worst case with an active operator and borrower: debt pinned to the ceiling, exec every hour, set every tau.
    function testWorstCaseGrowthOverThirtyDays() public {
        beam.addIlk(ETH, 10_000 * M, MAX_GAP, TTL, 20_000);
        _set(ETH, 200 * M, MAX_GAP, TTL);
        uint256 start = _ceiling(ETH);
        uint256 highs;
        for (uint256 h = 0; h < 30 * 24; h++) {
            _frob(ETH, int256(_ceiling(ETH) - _debt(ETH)));
            uint256 before = _ceiling(ETH);
            (,,,, uint128 toc) = beam.cfgs(ETH);
            if (block.timestamp >= toc + TAU) _set(ETH, 2 * _debt(ETH), MAX_GAP, TTL);
            else autoLine.exec(ETH);
            if (_ceiling(ETH) > before) highs++;
            _next(1 hours);
        }
        assertLe(highs, 30 days / TTL + 30 days / TAU + 2);
        assertLe(_ceiling(ETH) - start, highs * MAX_GAP);
    }
}
