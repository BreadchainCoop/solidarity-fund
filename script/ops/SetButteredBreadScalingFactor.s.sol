// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import {Script, console2} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ButteredBread} from "src/ButteredBread.sol";

/**
 * @title Set ButteredBread scaling factor
 * @notice Changes the scaling factor of a ButteredBread LP and re-syncs every current holder in the same call (#217)
 * @dev `run` simulates the change as the current owner and prints the calldata to submit, e.g. through the Safe
 *  Transaction Builder. `execute` broadcasts it directly, for an owner that is an EOA.
 *
 *  Both refuse to continue unless the holder list in the config covers every LP token the contract holds, so a
 *  stale or incomplete list can't silently leave someone on the old factor.
 *
 *  Usage:
 *    forge script script/ops/SetButteredBreadScalingFactor.s.sol --rpc-url gnosis
 *    forge script script/ops/SetButteredBreadScalingFactor.s.sol --sig "execute()" --rpc-url gnosis --broadcast \
 *      --private-key <owner key>
 */
contract SetButteredBreadScalingFactor is Script {
    using stdJson for string;

    /// @notice Largest amount, in wei, a holder may end up below `lpBalance * factor / 100`
    /// @dev Positions opened before #208 floored each deposit's mint separately, so they hold a few wei less
    uint256 public constant MAX_ROUNDING_SHORTFALL = 100;

    string public configPath = "./script/ops/config/butteredBreadScalingFactor.json";

    /// @notice The holder list doesn't add up to the LP tokens held by the contract
    error IncompleteHolderList(uint256 listedLpBalance, uint256 contractLpBalance);
    /// @notice A holder's ButteredBread balance after the change isn't what the new factor implies
    error UnexpectedBalance(address holder, uint256 expected, uint256 actual);

    struct Config {
        ButteredBread butteredBread;
        address lp;
        uint256 factor;
        address[] holders;
    }

    /// @notice Validate the config, simulate the change as the current owner and print the calldata to submit
    function run() external {
        Config memory config = loadConfig();
        checkHolderList(config);

        bytes memory data =
            abi.encodeCall(ButteredBread.modifyScalingFactor, (config.lp, config.factor, config.holders));
        console2.log("Owner:", config.butteredBread.owner());
        console2.log("Target:", address(config.butteredBread));
        console2.log("Calldata:");
        console2.logBytes(data);

        vm.prank(config.butteredBread.owner());
        config.butteredBread.modifyScalingFactor(config.lp, config.factor, config.holders);
        checkResult(config);
        console2.log("Simulation passed for holders:", config.holders.length);
    }

    /// @notice Validate the config and broadcast the change from the configured signer, which must be the owner
    function execute() external {
        Config memory config = loadConfig();
        checkHolderList(config);

        vm.startBroadcast();
        config.butteredBread.modifyScalingFactor(config.lp, config.factor, config.holders);
        vm.stopBroadcast();

        checkResult(config);
    }

    /// @notice Read the target contract, LP, factor and holder list from the config file
    function loadConfig() public view returns (Config memory config) {
        string memory json = vm.readFile(configPath);
        config.butteredBread = ButteredBread(json.readAddress("._butteredBread"));
        config.lp = json.readAddress("._lp");
        config.factor = json.readUint("._factor");
        config.holders = json.readAddressArray("._holders");
    }

    /// @notice Revert unless the listed holders' LP balances add up to the contract's LP balance
    /// @dev Also catches duplicate entries, which would push the sum above the contract balance
    function checkHolderList(Config memory config) public view {
        uint256 listed;
        for (uint256 i; i < config.holders.length; ++i) {
            listed += config.butteredBread.accountToLPBalance(config.holders[i], config.lp);
        }

        uint256 held = IERC20(config.lp).balanceOf(address(config.butteredBread));
        if (listed != held) revert IncompleteHolderList(listed, held);
    }

    /// @notice Revert unless every holder now holds `lpBalance * factor / 100`, allowing legacy rounding
    /// @dev Assumes the configured LP is the only allowlisted LP, as it is on Gnosis today; otherwise a holder's
    ///  ButteredBread balance also includes their other positions
    function checkResult(Config memory config) public view {
        uint256 fixedPointPercent = config.butteredBread.FIXED_POINT_PERCENT();
        for (uint256 i; i < config.holders.length; ++i) {
            address holder = config.holders[i];
            uint256 expected =
                config.butteredBread.accountToLPBalance(holder, config.lp) * config.factor / fixedPointPercent;
            uint256 actual = config.butteredBread.balanceOf(holder);

            if (actual > expected || expected - actual > MAX_ROUNDING_SHORTFALL) {
                revert UnexpectedBalance(holder, expected, actual);
            }
        }
    }
}
