// SPDX-License-Identifier: AGPL-3.0-or-later
// Unaudited.
pragma solidity 0.8.24;

interface VatLike {
    function ilks(bytes32) external view returns (uint256 Art, uint256 rate, uint256 spot, uint256 line, uint256 dust);
}

interface AutoLineLike {
    function vat() external view returns (address);
    function ilks(bytes32) external view returns (uint256 line, uint256 gap, uint48 ttl, uint48 last, uint48 lastInc);
    function setIlk(bytes32 ilk, uint256 line, uint256 gap, uint256 ttl) external;
    function exec(bytes32 ilk) external returns (uint256);
}

/// @title  Core Vaults DC-IAM BEAM
/// @notice Lets a whitelisted operator change the DC-IAM `line`, `gap` and `ttl` of listed vault types without a spell,
///         inside limits that only governance can change.
/// @dev    This contract is a ward of the DC-IAM, whose wards control EVERY vault type, including Allocator Vaults and
///         the LitePSM. The `cfgs[ilk].maxLine > 0` check in `set` and `cut` is what confines the operator. Never add a
///         path that reaches the DC-IAM without it, nor one that exposes `rely`, `deny` or `remIlk`.
contract DCIAMBEAM {
    struct Cfg {
        uint256 maxLine; // Highest DC-IAM line the operator may set  [rad]
        uint256 maxGap;  // Highest DC-IAM gap the operator may set   [rad]
        uint64  minTtl;  // Shortest DC-IAM ttl the operator may set  [seconds]
        uint64  pct;     // Highest line as a share of current debt   [bps, 12000 = 120%]
        uint128 toc;     // Last time set() touched this ilk          [timestamp]
    }

    struct ParamChange {
        bytes32 ilk;
        uint256 line; // [rad]
        uint256 gap;  // [rad]
        uint256 ttl;  // [seconds]
    }

    uint256 internal constant BPS = 10_000;
    uint256 internal constant MAX_TTL = 30 days;

    AutoLineLike public immutable autoLine;
    VatLike      public immutable vat;

    mapping(address => uint256) public wards;
    mapping(address => uint256) public buds;
    mapping(bytes32 => Cfg)     public cfgs;
    uint8  public bad; // Circuit breaker
    uint64 public tau; // Cooldown between set() calls on one ilk [seconds]

    event Rely(address indexed usr);
    event Deny(address indexed usr);
    event Kiss(address indexed usr);
    event Diss(address indexed usr);
    event File(bytes32 indexed what, uint256 data);
    event AddIlk(bytes32 indexed ilk, uint256 maxLine, uint256 maxGap, uint256 minTtl, uint256 pct);
    event DelIlk(bytes32 indexed ilk);
    event Set(bytes32 indexed ilk, uint256 line, uint256 gap, uint256 ttl);
    event Cut(bytes32 indexed ilk, uint256 line);

    modifier auth() { require(wards[msg.sender] == 1, "DCIAMBEAM/not-authorized"); _; }
    modifier toll() { require(buds[msg.sender] == 1, "DCIAMBEAM/not-facilitator"); _; }
    modifier good() { require(bad == 0, "DCIAMBEAM/module-halted"); _; }

    constructor(address autoLine_) {
        autoLine = AutoLineLike(autoLine_);
        vat = VatLike(autoLine.vat());
        wards[msg.sender] = 1;
        emit Rely(msg.sender);
    }

    // --- Administration (governance, and the Mom for `bad`) ---

    function rely(address usr) external auth { wards[usr] = 1; emit Rely(usr); }
    function deny(address usr) external auth { wards[usr] = 0; emit Deny(usr); }
    function kiss(address usr) external auth { buds[usr] = 1; emit Kiss(usr); }
    function diss(address usr) external auth { buds[usr] = 0; emit Diss(usr); }

    function file(bytes32 what, uint256 data) external auth {
        if (what == "bad") {
            require(data <= 1, "DCIAMBEAM/invalid-bad-value");
            bad = uint8(data);
        } else if (what == "tau") {
            require(data >= 1 days && data <= 365 days, "DCIAMBEAM/invalid-tau-value");
            tau = uint64(data);
        } else revert("DCIAMBEAM/file-unrecognized-param");
        emit File(what, data);
    }

    /// @notice List a vault type, or change the limits of a listed one.
    /// @dev    Does not touch the DC-IAM: values already above a lowered limit stay until the next `set`, `cut` or spell.
    function addIlk(bytes32 ilk, uint256 maxLine, uint256 maxGap, uint256 minTtl, uint256 pct) external auth {
        (, uint256 rate,,,) = vat.ilks(ilk);
        require(rate > 0,                              "DCIAMBEAM/ilk-not-initialized");
        require(maxLine > 0,                           "DCIAMBEAM/invalid-maxLine");
        require(maxGap > 0 && maxGap <= maxLine,       "DCIAMBEAM/invalid-maxGap");
        require(minTtl >= 1 hours && minTtl <= MAX_TTL, "DCIAMBEAM/invalid-minTtl");
        require(pct >= BPS && pct <= 2 * BPS,          "DCIAMBEAM/invalid-pct");
        // Keep toc, so that re-filing the limits does not skip the cooldown.
        cfgs[ilk] = Cfg(maxLine, maxGap, uint64(minTtl), uint64(pct), cfgs[ilk].toc);
        emit AddIlk(ilk, maxLine, maxGap, minTtl, pct);
    }

    /// @notice Unlist a vault type. Its DC-IAM settings stay as they are. Clears the cooldown.
    function delIlk(bytes32 ilk) external auth {
        delete cfgs[ilk];
        emit DelIlk(ilk);
    }

    // --- Operator ---

    /// @notice Change the settings of one or more vault types. One call per vault type every `tau`.
    /// @dev    `setIlk` zeroes the DC-IAM increase timer, so each `set` allows one increase without waiting `ttl`.
    ///         That is why `tau` has a one day floor.
    /// @param  updates New settings, in strictly ascending ilk order, which rules out duplicates.
    function set(ParamChange[] calldata updates) external toll good {
        require(updates.length > 0, "DCIAMBEAM/empty-batch");
        require(tau > 0, "DCIAMBEAM/tau-not-set");

        bytes32 prev;
        for (uint256 i = 0; i < updates.length; i++) {
            ParamChange calldata u = updates[i];
            require(u.ilk > prev, "DCIAMBEAM/updates-out-of-order");
            prev = u.ilk;

            Cfg memory cfg = cfgs[u.ilk];
            require(cfg.maxLine > 0,                      "DCIAMBEAM/ilk-not-added");
            require(block.timestamp >= cfg.toc + tau,     "DCIAMBEAM/too-early");
            require(u.line > 0 && u.line <= cfg.maxLine,  "DCIAMBEAM/line-out-of-bounds");
            require(u.gap > 0 && u.gap <= cfg.maxGap,     "DCIAMBEAM/gap-out-of-bounds");
            require(u.ttl >= cfg.minTtl && u.ttl <= MAX_TTL, "DCIAMBEAM/ttl-out-of-bounds");

            (uint256 oldLine,,,,) = autoLine.ilks(u.ilk);
            require(oldLine > 0, "DCIAMBEAM/ilk-not-in-autoline");

            if (u.line > oldLine) {
                // Only raises are tied to debt: a line that falling debt has left above `pct` may be kept or lowered.
                (uint256 Art, uint256 rate,,,) = vat.ilks(u.ilk);
                require(u.line <= Art * rate / BPS * cfg.pct, "DCIAMBEAM/line-above-pct");
            }

            cfgs[u.ilk].toc = uint128(block.timestamp);
            autoLine.setIlk(u.ilk, u.line, u.gap, u.ttl);
            autoLine.exec(u.ilk);
            emit Set(u.ilk, u.line, u.gap, u.ttl);
        }
    }

    /// @notice Lower the ceiling of one vault type now, regardless of the cooldown. `line = 1` stops new borrowing.
    /// @dev    Also zeroes the DC-IAM increase timer. Requiring `line <= vatLine` makes that harmless: until the next
    ///         `set`, the ceiling cannot go above where it stood before the cut.
    function cut(bytes32 ilk, uint256 line) external toll good {
        require(cfgs[ilk].maxLine > 0, "DCIAMBEAM/ilk-not-added");
        (uint256 oldLine, uint256 gap, uint48 ttl,,) = autoLine.ilks(ilk);
        require(oldLine > 0, "DCIAMBEAM/ilk-not-in-autoline");
        (,,, uint256 vatLine,) = vat.ilks(ilk);
        require(line > 0 && line < oldLine && line <= vatLine, "DCIAMBEAM/not-a-cut");

        autoLine.setIlk(ilk, line, gap, ttl);
        autoLine.exec(ilk);
        emit Cut(ilk, line);
    }
}
