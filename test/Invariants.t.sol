// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Base, VatLike, AutoLineLike} from "./Base.t.sol";
import {DCIAMBEAM} from "src/DCIAMBEAM.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Random but valid operator, borrower, keeper and time actions on two listed vault types.
contract Handler is Test {
    uint256 internal constant RAY = 1e27;

    DCIAMBEAM    internal immutable beam;
    VatLike      internal immutable vat;
    AutoLineLike internal immutable autoLine;
    address      internal immutable operator;
    address      internal immutable borrower;

    bytes32[2] internal ilks = [bytes32("ETH-A"), bytes32("WSTETH-A")];

    mapping(bytes32 => uint256) public peak;  // highest ceiling seen
    mapping(bytes32 => uint256) public highs; // number of times the peak rose
    uint256 public sets;
    uint256 public cuts;
    bool    public limitBroken;
    bool    public cutRaised;

    constructor(DCIAMBEAM beam_, VatLike vat_, AutoLineLike autoLine_, address operator_, address borrower_) {
        (beam, vat, autoLine, operator, borrower) = (beam_, vat_, autoLine_, operator_, borrower_);
        for (uint256 i = 0; i < 2; i++) peak[ilks[i]] = _ceiling(ilks[i]);
    }

    function _ceiling(bytes32 ilk) internal view returns (uint256 line) { (,,, line,) = vat.ilks(ilk); }

    function _track(bytes32 ilk) internal {
        uint256 c = _ceiling(ilk);
        if (c > peak[ilk]) { peak[ilk] = c; highs[ilk]++; }
    }

    function set(uint256 who, uint256 line, uint256 gap, uint256 ttl) external {
        bytes32 ilk = ilks[who % 2];
        (uint256 maxLine, uint256 maxGap, uint64 minTtl, uint64 pct, uint128 toc) = beam.cfgs(ilk);
        if (block.timestamp < toc + beam.tau()) return;
        (uint256 Art, uint256 rate,,,) = vat.ilks(ilk);
        (uint256 oldLine,,,,) = autoLine.ilks(ilk);
        uint256 top = Art * rate / 10_000 * pct;
        if (top < oldLine) top = oldLine;
        if (top > maxLine) top = maxLine;

        DCIAMBEAM.ParamChange[] memory u = new DCIAMBEAM.ParamChange[](1);
        // Lean towards the loosest settings, which is where a bound would break.
        u[0].ilk  = ilk;
        u[0].line = line % 2 == 0 ? top : bound(line, 1, top);
        u[0].gap  = gap % 2 == 0 ? maxGap : bound(gap, 1, maxGap);
        u[0].ttl  = ttl % 2 == 0 ? minTtl : bound(ttl, minTtl, 30 days);
        vm.prank(operator);
        beam.set(u);
        sets++;

        (uint256 l, uint256 g, uint48 t,,) = autoLine.ilks(ilk);
        if (l > maxLine || g > maxGap || t < minTtl) limitBroken = true;
        _track(ilk);
    }

    function cut(uint256 who, uint256 line) external {
        bytes32 ilk = ilks[who % 2];
        (uint256 oldLine,,,,) = autoLine.ilks(ilk);
        uint256 before = _ceiling(ilk);
        uint256 top = before < oldLine ? before : oldLine - 1;
        if (top == 0) return;
        vm.prank(operator);
        beam.cut(ilk, bound(line, top - top / 20, top));
        cuts++;
        if (_ceiling(ilk) > before) cutRaised = true;
        _track(ilk);
    }

    function exec(uint256 who) external {
        bytes32 ilk = ilks[who % 2];
        autoLine.exec(ilk);
        _track(ilk);
    }

    function borrow(uint256 who, uint256 amt) external {
        bytes32 ilk = ilks[who % 2];
        (uint256 Art, uint256 rate,, uint256 line,) = vat.ilks(ilk);
        if (line <= Art * rate) return;
        uint256 room = (line - Art * rate) / rate;
        amt = amt % 2 == 0 ? room : bound(amt, 0, room);
        vm.prank(borrower);
        vat.frob(ilk, borrower, borrower, borrower, 0, int256(amt));
    }

    function repay(uint256 who, uint256 amt) external {
        bytes32 ilk = ilks[who % 2];
        (uint256 Art,,,,) = vat.ilks(ilk);
        vm.prank(borrower);
        vat.frob(ilk, borrower, borrower, borrower, 0, -int256(bound(amt, 0, Art / 10)));
    }

    function wait_(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1, 3 days));
        vm.roll(block.number + 1);
    }
}

contract InvariantsTest is Base {
    Handler internal handler;
    uint256 internal start;
    uint256 internal lineSurplus;
    bytes32 internal allocHash;

    function setUp() public override {
        super.setUp();
        vat.file("Line", vat.Line() + 100_000 * M); // see testCutBelowDebtUsesGlobalHeadroom
        beam.addIlk(ETH,    1000 * M, MAX_GAP, TTL, PCT);
        beam.addIlk(WSTETH, 1000 * M, MAX_GAP, TTL, PCT);
        handler     = new Handler(beam, vat, autoLine, operator, borrower);
        start       = block.timestamp;
        lineSurplus = vat.Line() - _sumLines();
        allocHash   = _allocHash();
        targetContract(address(handler));
    }

    function _sumLines() internal view returns (uint256) { return _ceiling(ETH) + _ceiling(WSTETH) + _ceiling(ALLOC); }

    function _allocHash() internal view returns (bytes32) {
        (uint256 l, uint256 g, uint48 t, uint48 last, uint48 inc) = autoLine.ilks(ALLOC);
        return keccak256(abi.encode(l, g, t, last, inc, _ceiling(ALLOC)));
    }

    function invariant_unlistedIlkUntouched() public view { assertEq(_allocHash(), allocHash); }
    function invariant_limitsHoldAfterSet() public view { assertFalse(handler.limitBroken()); }
    function invariant_cutNeverRaises() public view { assertFalse(handler.cutRaised()); }
    function invariant_globalLineTracksCeilings() public view { assertEq(vat.Line() - _sumLines(), lineSurplus); }

    function invariant_newHighsBounded() public view {
        uint256 t = block.timestamp - start;
        assertLe(handler.highs(ETH),    t / TTL + t / TAU + 2);
        assertLe(handler.highs(WSTETH), t / TTL + t / TAU + 2);
    }

    function invariant_operatorCannotChangeConfig() public view {
        assertEq(beam.wards(address(this)), 1);
        assertEq(beam.wards(operator), 0);
        assertEq(beam.buds(operator), 1);
        assertEq(autoLine.wards(operator), 0);
        assertEq(beam.tau(), TAU);
        assertEq(beam.bad(), 0);
        (uint256 maxLine, uint256 maxGap, uint64 minTtl, uint64 pct,) = beam.cfgs(ETH);
        assertEq(maxLine, 1000 * M);
        assertEq(maxGap, MAX_GAP);
        assertEq(minTtl, TTL);
        assertEq(pct, PCT);
    }
}
