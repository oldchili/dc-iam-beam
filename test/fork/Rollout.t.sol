// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MCD, DssInstance} from "dss-test/MCD.sol";
import {DCIAMBEAM} from "src/DCIAMBEAM.sol";
import {DCIAMBEAMMom} from "src/DCIAMBEAMMom.sol";
import {DCIAMBEAMDeploy, DCIAMBEAMInstance} from "deploy/DCIAMBEAMDeploy.sol";
import "deploy/DCIAMBEAMInit.sol";

interface ChiefLike {
    function hat() external view returns (address);
}

interface LineMomLike {
    function wipe(bytes32) external returns (uint256);
}

/// @dev Plays the pause proxy. External, so that prank and expectRevert apply to a whole spell.
contract SpellRunner {
    function init(DssInstance memory dss, DCIAMBEAMInstance memory inst, DCIAMBEAMConfig memory cfg) external {
        DCIAMBEAMInit.init(dss, inst, cfg);
    }
    function relaunch(DssInstance memory dss, RelaunchParams[] memory p) external {
        DCIAMBEAMInit.relaunch(dss, p);
    }
}

/// @notice Both spells against live mainnet state. Skipped unless ETH_RPC_URL is set. FORK_BLOCK pins a block.
contract RolloutForkTest is Test {
    using MCD for *;

    address internal constant CHAINLOG = 0xdA0Ab1e0017DEbCd72Be8599041a2aa3bA7e740F;
    uint256 internal constant RAD = 1e45;
    uint256 internal constant K   = 1e3 * RAD;

    DssInstance       internal dss;
    DCIAMBEAMInstance internal inst;
    DCIAMBEAM         internal beam;
    AutoLineLike      internal autoLine;
    address           internal pauseProxy;
    address           internal operator = makeAddr("operator");

    bytes32[7] internal ILKS = [bytes32("ETH-A"), "ETH-B", "ETH-C", "WBTC-A", "WBTC-C", "WSTETH-A", "WSTETH-B"];
    uint256[7] internal GAPS = [3000 * K, 250 * K, 3000 * K, 100 * K, 100 * K, 500 * K, 500 * K];
    // Spec proposals ("Guess"): 1.5x debt on December 25, 2026.
    uint256[7] internal MAX_LINES = [225_150 * K, 1815 * K, 244_800 * K, 870 * K, 1425 * K, 5805 * K, 3000 * K];

    function setUp() public {
        string memory url = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(url).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blk = vm.envOr("FORK_BLOCK", uint256(0));
        if (blk == 0) vm.createSelectFork(url);
        else vm.createSelectFork(url, blk);

        dss        = MCD.loadFromChainlog(CHAINLOG);
        pauseProxy = dss.chainlog.getAddress("MCD_PAUSE_PROXY");
        autoLine   = AutoLineLike(dss.chainlog.getAddress("MCD_IAM_AUTO_LINE"));
        inst       = DCIAMBEAMDeploy.deploy(address(this), pauseProxy, address(autoLine));
        beam       = DCIAMBEAM(inst.beam);
        vm.etch(pauseProxy, type(SpellRunner).runtimeCode);
    }

    function _cfg() internal view returns (DCIAMBEAMConfig memory cfg) {
        cfg.tau     = 7 days;
        cfg.bud     = operator;
        cfg.beamKey = "MCD_DCIAMBEAM";
        cfg.momKey  = "DCIAMBEAM_MOM";
        cfg.limits  = new IlkLimits[](7);
        for (uint256 i = 0; i < 7; i++) {
            cfg.limits[i] = IlkLimits(ILKS[i], MAX_LINES[i], 2 * GAPS[i], 1 days, 12_000);
        }
    }

    function _debt(bytes32 ilk) internal view returns (uint256) {
        (uint256 Art, uint256 rate,,,) = dss.vat.ilks(ilk);
        return Art * rate;
    }

    function _ceiling(bytes32 ilk) internal view returns (uint256 line) { (,,, line,) = dss.vat.ilks(ilk); }

    function _relaunchParams() internal view returns (RelaunchParams[] memory p) {
        p = new RelaunchParams[](7);
        for (uint256 i = 0; i < 7; i++) {
            p[i] = RelaunchParams(ILKS[i], _debt(ILKS[i]) / 100 * 120, GAPS[i], 1 days);
        }
    }

    function _init() internal { SpellRunner(pauseProxy).init(dss, inst, _cfg()); }
    function _relaunch() internal { SpellRunner(pauseProxy).relaunch(dss, _relaunchParams()); }

    function _set(bytes32 ilk, uint256 line, uint256 gap) internal {
        DCIAMBEAM.ParamChange[] memory u = new DCIAMBEAM.ParamChange[](1);
        u[0] = DCIAMBEAM.ParamChange(ilk, line, gap, 1 days);
        vm.prank(operator);
        beam.set(u);
    }

    function _others() internal view returns (bytes32) {
        bytes32[4] memory ilks =
            [bytes32("ALLOCATOR-SPARK-A"), "ALLOCATOR-GROVE-A", "ALLOCATOR-PRYSM-A", "LITE-PSM-USDC-A"];
        bytes memory acc;
        for (uint256 i = 0; i < 4; i++) {
            (uint256 l, uint256 g, uint48 t, uint48 last, uint48 inc) = autoLine.ilks(ilks[i]);
            require(l > 0, "expected in the DC-IAM");
            acc = abi.encode(acc, l, g, t, last, inc, _ceiling(ilks[i]));
        }
        return keccak256(acc);
    }

    function testDeployOwnership() public view {
        assertEq(beam.wards(pauseProxy), 1);
        assertEq(beam.wards(address(this)), 0);
        assertEq(DCIAMBEAMMom(inst.mom).owner(), pauseProxy);
    }

    function testInit() public {
        _init();
        assertEq(beam.wards(inst.mom), 1);
        assertEq(beam.buds(operator), 1);
        assertEq(beam.tau(), 7 days);
        assertEq(DCIAMBEAMMom(inst.mom).authority(), dss.chainlog.getAddress("MCD_ADM"));
        assertEq(dss.chainlog.getAddress("MCD_DCIAMBEAM"), inst.beam);
        assertEq(dss.chainlog.getAddress("DCIAMBEAM_MOM"), inst.mom);
        for (uint256 i = 0; i < 7; i++) {
            (uint256 maxLine,,,,) = beam.cfgs(ILKS[i]);
            assertEq(maxLine, MAX_LINES[i]);
        }
        vm.expectRevert("DCIAMBEAMInit/already-configured");
        SpellRunner(pauseProxy).init(dss, inst, _cfg());
    }

    function testOperatorCannotActBeforeRelaunch() public {
        _init();
        vm.expectRevert("DCIAMBEAM/ilk-not-in-autoline");
        this.setExternal("ETH-A", 100_000 * K, 3000 * K);
    }

    function setExternal(bytes32 ilk, uint256 line, uint256 gap) external { _set(ilk, line, gap); }

    function testRelaunch() public {
        _init();
        bytes32 others     = _others();
        uint256 globalLine = dss.vat.Line();
        _relaunch();

        uint256 opened;
        for (uint256 i = 0; i < 7; i++) {
            uint256 debt     = _debt(ILKS[i]);
            uint256 line     = debt / 100 * 120;
            uint256 expected = debt + GAPS[i] < line ? debt + GAPS[i] : line;
            assertEq(_ceiling(ILKS[i]), expected);
            opened += expected - debt;
        }
        assertEq(dss.vat.Line() - globalLine, opened, "existing debt is not counted twice");
        assertLe(opened, 7450 * K);
        assertEq(_others(), others, "Allocators and LitePSM unchanged");

        RelaunchParams[] memory again = _relaunchParams();
        vm.expectRevert("DCIAMBEAMInit/not-wound-down");
        SpellRunner(pauseProxy).relaunch(dss, again);
    }

    function testOperatorAfterRelaunch() public {
        _init();
        _relaunch();
        bytes32 others = _others();

        uint256 line = _debt("ETH-A") / 100 * 110;
        _set("ETH-A", line, 6000 * K);
        assertEq(_ceiling("ETH-A"), _debt("ETH-A") + 6000 * K);

        vm.prank(operator);
        beam.cut("ETH-A", 1);
        assertEq(_ceiling("ETH-A"), 1);
        assertEq(_others(), others, "Allocators and LitePSM unchanged");
    }

    function testGovernanceHatCanHaltWithoutDelay() public {
        _init();
        address hat = ChiefLike(dss.chainlog.getAddress("MCD_ADM")).hat();
        vm.prank(hat);
        DCIAMBEAMMom(inst.mom).halt(inst.beam);
        assertEq(beam.bad(), 1);

        vm.prank(address(0xBAD));
        vm.expectRevert("DCIAMBEAMMom/not-authorized");
        DCIAMBEAMMom(inst.mom).halt(inst.beam);
    }

    function testLiveLineMomWipeSticks() public {
        _init();
        _relaunch();
        address hat = ChiefLike(dss.chainlog.getAddress("MCD_ADM")).hat();
        LineMomLike lineMom = LineMomLike(dss.chainlog.getAddress("LINE_MOM"));
        vm.prank(hat);
        lineMom.wipe("ETH-A");
        vm.expectRevert("DCIAMBEAM/ilk-not-in-autoline");
        this.setExternal("ETH-A", 100_000 * K, 3000 * K);
        assertEq(_ceiling("ETH-A"), 0);
    }
}
