# Operations

Scripts for owner actions on deployed contracts.

## Change the ButteredBread scaling factor

`SetButteredBreadScalingFactor.s.sol` builds and checks one Safe batch with two calls:

1. `ProxyAdmin.upgradeAndCall(ButteredBread, newImplementation, "")` upgrades ButteredBread to this repository's implementation.
2. `ButteredBread.modifyScalingFactor(lp, factor, holders)` changes how much ButteredBread (voting power) each LP token earns, and re-syncs every current holder in the same call.

See #217 for why the BREAD/WXDAI factor moves from 32 to 400. The factor is per LP token, not per dollar. One BREAD/WXDAI LP token is worth its Curve virtual price (about 1.89 in late 2026), so a factor of about 189 counts both pooled assets at $1 each, and 400 gives roughly 2.1X that.

### Why the upgrade comes first

The implementation live on Gnosis predates e82eea5. In that version each deposit rounds its own mint down, so a holder can end up a wei or two short of `LP × factor / 100`. A full withdrawal then tries to burn slightly more than the holder has and reverts. At factor 32 this already blocks a few holders. Changing the factor without the upgrade spreads it to most of them (14 of 17 at block 49,701,240). After the upgrade every holder can withdraw in full. `testFactorChangeAloneLeavesHoldersUnableToExit` in the fork test shows the difference.

The Safe `0x918dEf5d593F46735f74F9E2B280Fe51AF3A99ad` owns both ButteredBread and its ProxyAdmin `0x671180547cD5AAaedEf2B087d3d7Ed9166AfceB6`, so one batch does both calls atomically.

### 1. Deploy the implementation

Any funded key can deploy it. It does not need to be the Safe.

```
forge script script/ops/SetButteredBreadScalingFactor.s.sol --sig "deployImplementation()" --rpc-url gnosis --broadcast --private-key <any funded key>
```

Put the printed address in `_implementation` in `config/butteredBreadScalingFactor.json`. Verifying the contract on Gnosisscan or Blockscout lets the signers check what they are upgrading to.

### 2. Refresh the holder list

`config/butteredBreadScalingFactor.json` holds the contracts, the new factor and the holder list. Right before building the batch, rebuild `_holders` from every account that has emitted `ButterAdded` for the LP and still has a non-zero `accountToLPBalance`, and set `_holdersListedAtBlock` to the block you read them at.

The script and the fork test refuse to run if the listed holders' LP balances don't add up exactly to the LP tokens held by ButteredBread, so a stale or incomplete list fails before anything is sent. Anyone who deposits after the list is built stays on the old factor until their next deposit or withdrawal, then catches up.

### 3. Check it on a fork

```
forge test --match-contract ButteredBreadScalingFactorForkTest --fork-url "https://rpc.gnosischain.com"
```

The fork test runs against the latest block. It checks the holder list, the upgrade (no balance, delegate or setting changes), the new balances, partial and full withdrawals for every holder, new and late depositors, and the Safe file.

### 4. Simulate and write the Safe file

```
forge script script/ops/SetButteredBreadScalingFactor.s.sol --rpc-url gnosis
```

This simulates the whole batch as the Safe on the current chain state. It checks every holder's new balance and that every holder can withdraw in full, then writes `script/ops/out/butteredBreadScalingFactor.safe.json`. With `_implementation` left at zero it simulates against a local copy and writes no file.

### 5. Submit

In the Safe app, open the Transaction Builder, drag in `script/ops/out/butteredBreadScalingFactor.safe.json`, create the batch and collect the signatures. Afterwards `scalingFactors(lp)` should return the new factor.

Voting power is measured over the previous completed cycle, so the new weight takes full effect one cycle after the batch executes.
