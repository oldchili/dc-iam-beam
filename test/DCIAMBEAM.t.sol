// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Base} from "./Base.t.sol";
import {DCIAMBEAM} from "src/DCIAMBEAM.sol";

contract DCIAMBEAMTest is Base {
    event Rely(address indexed usr);
    event Deny(address indexed usr);
    event Kiss(address indexed usr);
    event Diss(address indexed usr);
    event File(bytes32 indexed what, uint256 data);
    event AddIlk(bytes32 indexed ilk, uint256 maxLine, uint256 maxGap, uint256 minTtl, uint256 pct);
    event DelIlk(bytes32 indexed ilk);
    event Set(bytes32 indexed ilk, uint256 line, uint256 gap, uint256 ttl);
    event Cut(bytes32 indexed ilk, uint256 line);

    // --- Construction and permissions ---

    function testConstructor() public {
        vm.expectEmit(true, true, true, true);
        emit Rely(address(this));
        DCIAMBEAM b = new DCIAMBEAM(address(autoLine));
        assertEq(address(b.autoLine()), address(autoLine));
        assertEq(address(b.vat()), address(vat));
        assertEq(b.wards(address(this)), 1);
        assertEq(b.tau(), 0);
    }

    function testFuzzAdminFunctionsNeedWard(address usr) public {
        vm.assume(usr != address(this) && usr != address(mom));
        bytes memory err = "DCIAMBEAM/not-authorized";
        vm.startPrank(usr);
        vm.expectRevert(err); beam.rely(usr);
        vm.expectRevert(err); beam.deny(address(this));
        vm.expectRevert(err); beam.kiss(usr);
        vm.expectRevert(err); beam.diss(operator);
        vm.expectRevert(err); beam.file("bad", 1);
        vm.expectRevert(err); beam.addIlk(ETH, 1, 1, TTL, PCT);
        vm.expectRevert(err); beam.delIlk(ETH);
    }

    function testFuzzOperatorFunctionsNeedBud(address usr) public {
        vm.assume(usr != operator);
        bytes memory err = "DCIAMBEAM/not-facilitator";
        vm.startPrank(usr);
        vm.expectRevert(err); beam.set(new DCIAMBEAM.ParamChange[](1));
        vm.expectRevert(err); beam.cut(ETH, 1);
    }

    function testWardIsNotOperator() public {
        vm.expectRevert("DCIAMBEAM/not-facilitator");
        beam.cut(ETH, 1);
    }

    function testRelyDenyKissDiss() public {
        address usr = address(0xBEEF);
        vm.expectEmit(true, true, true, true); emit Rely(usr); beam.rely(usr); assertEq(beam.wards(usr), 1);
        vm.expectEmit(true, true, true, true); emit Deny(usr); beam.deny(usr); assertEq(beam.wards(usr), 0);
        vm.expectEmit(true, true, true, true); emit Kiss(usr); beam.kiss(usr); assertEq(beam.buds(usr), 1);
        vm.expectEmit(true, true, true, true); emit Diss(usr); beam.diss(usr); assertEq(beam.buds(usr), 0);
    }

    function testDissTakesEffectAtOnce() public {
        beam.diss(operator);
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/not-facilitator");
    }

    // --- file ---

    function testFile() public {
        vm.expectEmit(true, true, true, true); emit File("bad", 1);
        beam.file("bad", 1);
        assertEq(beam.bad(), 1);
        beam.file("bad", 0);
        assertEq(beam.bad(), 0);
        beam.file("tau", 1 days);
        assertEq(beam.tau(), 1 days);
        beam.file("tau", 365 days);
        assertEq(beam.tau(), 365 days);
    }

    function testFileInvalid() public {
        vm.expectRevert("DCIAMBEAM/invalid-bad-value");         beam.file("bad", 2);
        vm.expectRevert("DCIAMBEAM/invalid-tau-value");         beam.file("tau", 0);
        vm.expectRevert("DCIAMBEAM/invalid-tau-value");         beam.file("tau", 1 days - 1);
        vm.expectRevert("DCIAMBEAM/invalid-tau-value");         beam.file("tau", 365 days + 1);
        vm.expectRevert("DCIAMBEAM/file-unrecognized-param");   beam.file("toc", 1);
    }

    // --- addIlk / delIlk ---

    function testAddIlk() public {
        vm.expectEmit(true, true, true, true);
        emit AddIlk(ETH, 10 * M, M, 1 hours, 10_000);
        beam.addIlk(ETH, 10 * M, M, 1 hours, 10_000);
        (uint256 maxLine, uint256 maxGap, uint64 minTtl, uint64 pct, uint128 toc) = beam.cfgs(ETH);
        assertEq(maxLine, 10 * M);
        assertEq(maxGap, M);
        assertEq(minTtl, 1 hours);
        assertEq(pct, 10_000);
        assertEq(toc, 0);
    }

    function testAddIlkInvalid() public {
        vm.expectRevert("DCIAMBEAM/ilk-not-initialized"); beam.addIlk("NOPE-A", M, M, TTL, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-maxLine");     beam.addIlk(ETH, 0, M, TTL, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-maxGap");      beam.addIlk(ETH, M, 0, TTL, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-maxGap");      beam.addIlk(ETH, M, M + 1, TTL, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-minTtl");      beam.addIlk(ETH, M, M, 1 hours - 1, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-minTtl");      beam.addIlk(ETH, M, M, 30 days + 1, PCT);
        vm.expectRevert("DCIAMBEAM/invalid-pct");         beam.addIlk(ETH, M, M, TTL, 9_999);
        vm.expectRevert("DCIAMBEAM/invalid-pct");         beam.addIlk(ETH, M, M, TTL, 20_001);
    }

    function testAddIlkAgainKeepsCooldown() public {
        _set(ETH, LINE, GAP, TTL);
        beam.addIlk(ETH, MAX_LINE, MAX_GAP, TTL, PCT);
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/too-early");
    }

    function testDelIlk() public {
        _set(ETH, LINE, GAP, TTL);
        vm.expectEmit(true, true, true, true); emit DelIlk(ETH);
        beam.delIlk(ETH);
        (uint256 maxLine,,,, uint128 toc) = beam.cfgs(ETH);
        assertEq(maxLine, 0);
        assertEq(toc, 0);
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/ilk-not-added");
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/ilk-not-added");
        beam.cut(ETH, 1);
        (uint256 line,,) = _params(ETH);
        assertEq(line, LINE, "DC-IAM settings unchanged");
    }

    // --- set ---

    function testSet() public {
        uint256 globalLine = vat.Line();
        uint256 ceiling    = _ceiling(ETH);

        vm.expectEmit(true, true, true, true);
        emit Set(ETH, 110 * M, 5 * M, 2 days);
        _set(ETH, 110 * M, 5 * M, 2 days);

        (uint256 line, uint256 gap, uint256 ttl) = _params(ETH);
        assertEq(line, 110 * M);
        assertEq(gap, 5 * M);
        assertEq(ttl, 2 days);
        assertEq(_ceiling(ETH), 105 * M, "applied in the same call");
        assertEq(vat.Line() - globalLine, _ceiling(ETH) - ceiling, "global Line moves by the same amount");
        (,,,, uint128 toc) = beam.cfgs(ETH);
        assertEq(toc, block.timestamp);
    }

    function testSetBounds() public {
        _setReverts(ETH, 0,            GAP,         TTL,         "DCIAMBEAM/line-out-of-bounds");
        _setReverts(ETH, MAX_LINE + 1, GAP,         TTL,         "DCIAMBEAM/line-out-of-bounds");
        _setReverts(ETH, LINE,         0,           TTL,         "DCIAMBEAM/gap-out-of-bounds");
        _setReverts(ETH, LINE,         MAX_GAP + 1, TTL,         "DCIAMBEAM/gap-out-of-bounds");
        _setReverts(ETH, LINE,         GAP,         TTL - 1,     "DCIAMBEAM/ttl-out-of-bounds");
        _setReverts(ETH, LINE,         GAP,         30 days + 1, "DCIAMBEAM/ttl-out-of-bounds");
        _set(ETH, LINE, MAX_GAP, 30 days);
    }

    function testSetLineCappedByDebt() public {
        _frob(ETH, int256(3 * M)); // debt 103M: 120% is 123.6M
        uint256 cap = 1236 * M / 10;
        _setReverts(ETH, cap + 1, GAP, TTL, "DCIAMBEAM/line-above-pct");
        _set(ETH, cap, GAP, TTL);
        (uint256 line,,) = _params(ETH);
        assertEq(line, cap);
    }

    function testSetDebtIncludesFees() public {
        vat.fold(ETH, address(this), int256(RAY / 100)); // +1%
        _set(ETH, 1212 * M / 10, GAP, TTL);
    }

    function testSetMaxLineBindsBeforePct() public {
        beam.addIlk(ETH, 121 * M, MAX_GAP, TTL, 20_000);
        _setReverts(ETH, 121 * M + 1, GAP, TTL, "DCIAMBEAM/line-out-of-bounds");
        _set(ETH, 121 * M, GAP, TTL);
    }

    function testLineAbovePctCanBeKeptOrLoweredButNotRaised() public {
        _frob(ETH, -int256(50 * M)); // debt 50M: 120% is 60M, line is 120M
        _setReverts(ETH, LINE + 1, GAP, TTL, "DCIAMBEAM/line-above-pct");
        _set(ETH, LINE, GAP, TTL);
        _next(TAU);
        _set(ETH, 100 * M, GAP, TTL);
    }

    function testCooldown() public {
        _set(ETH, LINE, GAP, TTL);
        _next(TAU - 1);
        _setReverts(ETH, LINE, GAP, TTL, "DCIAMBEAM/too-early");
        _next(1);
        _set(ETH, LINE, GAP, TTL);
    }

    function testCooldownIsPerIlk() public {
        _set(ETH, LINE, GAP, TTL);
        _set(WSTETH, LINE, GAP, TTL);
    }

    function testSetNeedsTau() public {
        DCIAMBEAM b = new DCIAMBEAM(address(autoLine));
        b.kiss(operator);
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/tau-not-set");
        b.set(new DCIAMBEAM.ParamChange[](1));
    }

    function testSetUnlisted() public {
        _setReverts(ALLOC, LINE, GAP, TTL, "DCIAMBEAM/ilk-not-added");
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/ilk-not-added");
        beam.cut(ALLOC, 1);
    }

    function testListedButNotInAutoLine() public {
        vat.init("NEW-A");
        beam.addIlk("NEW-A", M, M, TTL, PCT);
        _setReverts("NEW-A", M, M, TTL, "DCIAMBEAM/ilk-not-in-autoline");
        vm.prank(operator);
        vm.expectRevert("DCIAMBEAM/ilk-not-in-autoline");
        beam.cut("NEW-A", 1);
    }

    // --- batches ---

    function _batch(bytes32 a, uint256 lineA, bytes32 b, uint256 lineB)
        internal pure returns (DCIAMBEAM.ParamChange[] memory u)
    {
        u = new DCIAMBEAM.ParamChange[](2);
        u[0] = DCIAMBEAM.ParamChange(a, lineA, GAP, TTL);
        u[1] = DCIAMBEAM.ParamChange(b, lineB, GAP, TTL);
    }

    function testBatch() public {
        vm.prank(operator);
        beam.set(_batch(ETH, 110 * M, WSTETH, 115 * M));
        (uint256 a,,) = _params(ETH);
        (uint256 b,,) = _params(WSTETH);
        assertEq(a, 110 * M);
        assertEq(b, 115 * M);
    }

    function testBatchInvalid() public {
        vm.startPrank(operator);
        vm.expectRevert("DCIAMBEAM/empty-batch");
        beam.set(new DCIAMBEAM.ParamChange[](0));
        vm.expectRevert("DCIAMBEAM/updates-out-of-order");
        beam.set(_batch(WSTETH, LINE, ETH, LINE));
        vm.expectRevert("DCIAMBEAM/updates-out-of-order");
        beam.set(_batch(ETH, LINE, ETH, LINE));
        vm.expectRevert("DCIAMBEAM/line-out-of-bounds");
        beam.set(_batch(ETH, 110 * M, WSTETH, MAX_LINE + 1));
        vm.stopPrank();
        (uint256 line,,) = _params(ETH);
        assertEq(line, LINE, "one bad entry reverts the batch");
    }

    // --- cut ---

    function testCut() public {
        uint256 globalLine = vat.Line();
        vm.expectEmit(true, true, true, true);
        emit Cut(ETH, 90 * M);
        _cut(ETH, 90 * M);
        (uint256 line, uint256 gap, uint256 ttl) = _params(ETH);
        assertEq(line, 90 * M);
        assertEq(gap, GAP);
        assertEq(ttl, TTL);
        assertEq(_ceiling(ETH), 90 * M);
        assertEq(globalLine - vat.Line(), 13 * M);
        (,,,, uint128 toc) = beam.cfgs(ETH);
        assertEq(toc, 0, "cut does not use the cooldown");
    }

    function testCutInvalid() public {
        vm.startPrank(operator);
        vm.expectRevert("DCIAMBEAM/not-a-cut"); beam.cut(ETH, 0);
        vm.expectRevert("DCIAMBEAM/not-a-cut"); beam.cut(ETH, LINE);
        vm.expectRevert("DCIAMBEAM/not-a-cut"); beam.cut(ETH, 103 * M + 1); // above the live ceiling
        beam.cut(ETH, 103 * M);
        vm.expectRevert("DCIAMBEAM/not-a-cut"); beam.cut(ETH, 103 * M);     // not lower
    }

    function testCutDuringCooldown() public {
        _set(ETH, LINE, GAP, TTL);
        _cut(ETH, 90 * M);
    }

    function testFuzzCutNeverRaisesCeiling(uint256 line, uint256 repay) public {
        repay = bound(repay, 0, DEBT / RAY) * RAY;
        _frob(ETH, -int256(repay));
        line = bound(line, 1, _ceiling(ETH));
        uint256 before = _ceiling(ETH);
        _cut(ETH, line);
        assertLe(_ceiling(ETH), before);
        _next(TTL);
        autoLine.exec(ETH);
        assertLe(_ceiling(ETH), line);
    }
}
