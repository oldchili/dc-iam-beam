// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {ScriptTools} from "dss-test/ScriptTools.sol";
import {DCIAMBEAM} from "src/DCIAMBEAM.sol";
import {DCIAMBEAMMom} from "src/DCIAMBEAMMom.sol";

struct DCIAMBEAMInstance {
    address beam;
    address mom;
}

library DCIAMBEAMDeploy {
    /// @param deployer The address creating the contracts (the broadcaster in a script).
    /// @param owner    The final admin of both contracts: MCD_PAUSE_PROXY.
    function deploy(address deployer, address owner, address autoLine)
        internal
        returns (DCIAMBEAMInstance memory inst)
    {
        inst.beam = address(new DCIAMBEAM(autoLine));
        inst.mom  = address(new DCIAMBEAMMom());

        ScriptTools.switchOwner(inst.beam, deployer, owner);
        DCIAMBEAMMom(inst.mom).setOwner(owner);
    }
}
