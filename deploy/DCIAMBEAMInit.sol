// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {DssInstance} from "dss-test/MCD.sol";
import {DCIAMBEAMInstance} from "./DCIAMBEAMDeploy.sol";

interface BEAMLike {
    function autoLine() external view returns (address);
    function vat() external view returns (address);
    function bad() external view returns (uint8);
    function tau() external view returns (uint64);
    function rely(address) external;
    function kiss(address) external;
    function file(bytes32, uint256) external;
    function addIlk(bytes32, uint256, uint256, uint256, uint256) external;
}

interface MomLike {
    function owner() external view returns (address);
    function setAuthority(address) external;
}

interface AutoLineLike {
    function ilks(bytes32) external view returns (uint256, uint256, uint48, uint48, uint48);
    function rely(address) external;
    function setIlk(bytes32, uint256, uint256, uint256) external;
    function exec(bytes32) external returns (uint256);
}

struct IlkLimits {
    bytes32 ilk;
    uint256 maxLine; // [rad]
    uint256 maxGap;  // [rad]
    uint256 minTtl;  // [seconds]
    uint256 pct;     // [bps]
}

struct DCIAMBEAMConfig {
    uint256     tau;
    address     bud;
    bytes32     beamKey;
    bytes32     momKey;
    IlkLimits[] limits;
}

struct RelaunchParams {
    bytes32 ilk;
    uint256 line; // [rad]
    uint256 gap;  // [rad]
    uint256 ttl;  // [seconds]
}

/// @notice The two spells of the rollout. Both run as MCD_PAUSE_PROXY.
library DCIAMBEAMInit {
    /// @notice Onboarding spell: connect the BEAM and its Mom, set limits, add the operator.
    function init(DssInstance memory dss, DCIAMBEAMInstance memory inst, DCIAMBEAMConfig memory cfg) internal {
        BEAMLike beam = BEAMLike(inst.beam);
        address autoLine = dss.chainlog.getAddress("MCD_IAM_AUTO_LINE");

        require(beam.autoLine() == autoLine,         "DCIAMBEAMInit/autoLine-mismatch");
        require(beam.vat() == address(dss.vat),      "DCIAMBEAMInit/vat-mismatch");
        require(beam.bad() == 0,                     "DCIAMBEAMInit/already-halted");
        require(beam.tau() == 0,                     "DCIAMBEAMInit/already-configured");
        require(MomLike(inst.mom).owner() == dss.chainlog.getAddress("MCD_PAUSE_PROXY"), "DCIAMBEAMInit/mom-owner-mismatch");
        require(cfg.bud != address(0),               "DCIAMBEAMInit/no-operator");

        beam.rely(inst.mom);
        MomLike(inst.mom).setAuthority(dss.chainlog.getAddress("MCD_ADM"));

        beam.file("tau", cfg.tau);
        for (uint256 i = 0; i < cfg.limits.length; i++) {
            IlkLimits memory l = cfg.limits[i];
            beam.addIlk(l.ilk, l.maxLine, l.maxGap, l.minTtl, l.pct);
        }
        beam.kiss(cfg.bud);

        AutoLineLike(autoLine).rely(inst.beam);

        dss.chainlog.setAddress(cfg.beamKey, inst.beam);
        dss.chainlog.setAddress(cfg.momKey, inst.mom);
    }

    /// @notice Relaunch spell: put wound-down vault types back in the DC-IAM.
    /// @dev    The global `Line` still includes room for the debt these vault types had when their ceilings were set to
    ///         zero. The DC-IAM adds (new ceiling - old ceiling) to `Line`, so starting from zero would count that debt
    ///         twice. Setting the ceiling to current debt first, without touching `Line`, avoids it.
    ///         Only use this for vault types whose debt is still covered by the global `Line`.
    function relaunch(DssInstance memory dss, RelaunchParams[] memory params) internal {
        AutoLineLike autoLine = AutoLineLike(dss.chainlog.getAddress("MCD_IAM_AUTO_LINE"));

        for (uint256 i = 0; i < params.length; i++) {
            RelaunchParams memory p = params[i];

            (uint256 autoLineLine,,,,) = autoLine.ilks(p.ilk);
            (uint256 Art, uint256 rate,, uint256 vatLine,) = dss.vat.ilks(p.ilk);
            uint256 debt = Art * rate;
            require(autoLineLine == 0 && vatLine == 0, "DCIAMBEAMInit/not-wound-down");
            require(p.line > debt,                     "DCIAMBEAMInit/line-below-debt");

            dss.vat.file(p.ilk, "line", debt);
            autoLine.setIlk(p.ilk, p.line, p.gap, p.ttl);
            autoLine.exec(p.ilk);
        }
    }
}
