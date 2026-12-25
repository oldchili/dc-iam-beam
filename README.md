# Core Vaults DC-IAM BEAM

Lets a whitelisted operator change the DC-IAM `line`, `gap` and `ttl` of listed Core Vaults without a spell, inside
limits only governance can change. Implements the Core Vaults DC-IAM BEAM spec (December 25, 2026).

**Unaudited. Not deployed. The limits used in the tests are the spec's proposals, not agreed values.**

| Path | What it is |
|---|---|
| `src/DCIAMBEAM.sol` | The BEAM |
| `src/DCIAMBEAMMom.sol` | Halts the BEAM without the GSM delay |
| `deploy/DCIAMBEAMDeploy.sol`, `script/` | Deployment, owned by `MCD_PAUSE_PROXY` |
| `deploy/DCIAMBEAMInit.sol` | Libraries for the onboarding spell (`init`) and the relaunch spell (`relaunch`) |
| `test/vendor/` | Unmodified Vat, DssAutoLine and LineMom sources, used by the local tests |

## Run

```
make install
make test                                        # local tests; fork tests are skipped
ETH_RPC_URL=<mainnet rpc> make test              # also runs both spells against live state
FORK_BLOCK=<number> ETH_RPC_URL=<archive rpc> make test
```

Deploy dry run: `forge script script/DeployDCIAMBEAM.s.sol --rpc-url <rpc>`

## Operator actions

- `set` changes `line`, `gap` and `ttl`, once per `tau` per vault type. A raised `line` cannot exceed `pct` of debt.
- `cut` lowers a ceiling at any time. `cut(ilk, 1)` stops new borrowing. The operator can reopen it with `set`.

## Know before using

- **The vault list is the critical control.** The BEAM's DC-IAM permission covers every vault type, including Allocator
  Vaults and the LitePSM. Only the `ilk-not-added` checks confine the operator.
- **Halting the BEAM does not stop borrowing.** Use `LineMom.wipe` for that.
- **A cut below current debt also lowers the global `Line`.** The debt remains, so if `Line` has too little spare room,
  borrowing stops in every vault type. Check `Line - debt` before a large cut.
- **`gap` is headroom, not a daily limit.** Two increases can fall close together around the `ttl` boundary, or around a
  `set`, because `setIlk` zeroes the DC-IAM timer.
- **The growth bound counts new highs.** At most `T/ttl + T/tau + 2` increases over a period `T` take the ceiling to a new
  high. A cut also zeroes the timer, so extra increases can happen below the cut. They never exceed it.
- **`pct` follows live debt**, which anyone can raise up to the current ceiling. `maxLine` is the hard limit.
- **`relaunch` assumes the global `Line` still has room for the wound-down debt.** Confirm this when writing the spell.
- `MCD_DCIAMBEAM` and `DCIAMBEAM_MOM` are placeholder chainlog keys.
