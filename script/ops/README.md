# Operations

Scripts for owner actions on deployed contracts that don't need an upgrade.

## Change the ButteredBread scaling factor

`SetButteredBreadScalingFactor.s.sol` changes how much ButteredBread (voting power) each LP token earns and re-syncs every current holder in the same call, so nobody is left on the old factor. See #217 for why the BREAD/WXDAI factor moves from 32 to 400.

The factor is per LP token, not per dollar. One BREAD/WXDAI LP token is worth its Curve virtual price (about 1.89 in late 2026), so a factor of about 189 counts both pooled assets at $1 each. 400 gives roughly 2.1X that.

### 1. Refresh the holder list

`config/butteredBreadScalingFactor.json` holds the target, the new factor, the holder list and the block it was taken at. Before submitting, rebuild `_holders` from every account that has emitted `ButterAdded` for the LP and still has a non-zero `accountToLPBalance`, and set `_snapshotBlock` to the block you read them at.

The script and the fork test both refuse to run if the listed holders' LP balances don't add up exactly to the LP tokens held by ButteredBread, so a stale or incomplete list fails before anything is sent.

### 2. Check it on a fork

```
forge test --match-contract ButteredBreadScalingFactorForkTest --fork-url "https://rpc.gnosis.gateway.fm"
```

### 3. Simulate and get the calldata

```
forge script script/ops/SetButteredBreadScalingFactor.s.sol --rpc-url gnosis
```

This simulates the call as the current owner, checks every holder's new balance, and prints the target and calldata.

### 4. Submit

The owner is the Breadchain multisig `0x918dEf5d593F46735f74F9E2B280Fe51AF3A99ad`. Submit the printed calldata to ButteredBread (`0x680B581605DC0A6902735a80dE35Cb0Ef6E90865`) through the Safe Transaction Builder.

If the owner is ever an EOA instead, the script can broadcast directly:

```
forge script script/ops/SetButteredBreadScalingFactor.s.sol --sig "execute()" --rpc-url gnosis --broadcast --private-key <owner key>
```

Voting power is measured over the previous completed cycle, so the new weight takes full effect one cycle after the change.
