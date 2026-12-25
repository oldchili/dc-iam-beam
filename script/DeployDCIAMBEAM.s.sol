// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {DCIAMBEAMDeploy, DCIAMBEAMInstance} from "deploy/DCIAMBEAMDeploy.sol";

interface ChainlogLike {
    function getAddress(bytes32) external view returns (address);
}

/// @notice Deploys the BEAM and its Mom, owned by MCD_PAUSE_PROXY. Has no effect on Sky until the onboarding spell.
contract DeployDCIAMBEAM is Script {
    ChainlogLike internal constant CHAINLOG = ChainlogLike(0xdA0Ab1e0017DEbCd72Be8599041a2aa3bA7e740F);

    function run() external returns (DCIAMBEAMInstance memory inst) {
        address pauseProxy = CHAINLOG.getAddress("MCD_PAUSE_PROXY");
        address autoLine   = CHAINLOG.getAddress("MCD_IAM_AUTO_LINE");

        vm.startBroadcast();
        inst = DCIAMBEAMDeploy.deploy(msg.sender, pauseProxy, autoLine);
        vm.stopBroadcast();

        console2.log("DCIAMBEAM   ", inst.beam);
        console2.log("DCIAMBEAMMom", inst.mom);
    }
}
