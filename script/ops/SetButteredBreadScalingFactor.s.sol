// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import {Script, console2} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ButteredBread} from "src/ButteredBread.sol";

/// @notice The parts of the OpenZeppelin v5 `ProxyAdmin` used here
interface IButteredBreadProxyAdmin {
    function owner() external view returns (address);
    function upgradeAndCall(address proxy, address implementation, bytes memory data) external payable;
}

/// @notice State snapshot cheatcodes, which the pinned forge-std `Vm` interface doesn't declare yet
interface IVmStateSnapshots {
    function snapshotState() external returns (uint256 snapshotId);
    function revertToState(uint256 snapshotId) external returns (bool success);
}

/**
 * @title Set ButteredBread scaling factor
 * @notice Builds and checks the Safe batch that upgrades ButteredBread and then changes the scaling factor of an LP,
 *  re-syncing every current holder in the same transaction (#217)
 * @dev The upgrade has to come first. The implementation live on Gnosis predates e82eea5: a holder's ButteredBread can
 *  sit a few wei below `lpBalance * factor / 100`, and a full withdrawal then reverts in `_burn`. At factor 32 this
 *  affects a few holders; changing the factor without the upgrade spreads it to most of them.
 *
 *  Steps:
 *    1. `deployImplementation` deploys this repository's `ButteredBread` implementation. Any funded key can do this.
 *    2. Put its address in `_implementation` in the config.
 *    3. `run` validates the config, simulates the whole batch as the Safe on the current chain state, checks every
 *       holder's balance and that every holder can withdraw in full, then writes a Safe Transaction Builder file.
 *
 *  Usage:
 *    forge script script/ops/SetButteredBreadScalingFactor.s.sol --sig "deployImplementation()" --rpc-url gnosis \
 *      --broadcast --private-key <any funded key>
 *    forge script script/ops/SetButteredBreadScalingFactor.s.sol --rpc-url gnosis
 */
contract SetButteredBreadScalingFactor is Script {
    using stdJson for string;

    /// @notice Largest amount, in wei, a holder may end up below `lpBalance * factor / 100`
    /// @dev Positions opened before e82eea5 floored each deposit's mint separately, so they can hold a few wei less
    uint256 public constant MAX_ROUNDING_SHORTFALL = 100;
    /// @notice ERC-1967 implementation slot
    bytes32 public constant IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    string public configPath = "./script/ops/config/butteredBreadScalingFactor.json";
    string public batchDir = "./script/ops/out";
    string public batchPath = "./script/ops/out/butteredBreadScalingFactor.safe.json";

    /// @notice The holder list doesn't add up to the LP tokens held by the contract
    error IncompleteHolderList(uint256 listedLpBalance, uint256 contractLpBalance);
    /// @notice A holder's ButteredBread balance after the change isn't what the new factor implies
    error UnexpectedBalance(address holder, uint256 expected, uint256 actual);
    /// @notice A holder can't withdraw their full LP balance after the change
    error CannotWithdrawInFull(address holder);
    /// @notice ButteredBread and its ProxyAdmin aren't owned by the same account, so one Safe batch can't do both steps
    error OwnerMismatch(address butteredBreadOwner, address proxyAdminOwner);
    /// @notice The configured implementation has no code
    error ImplementationNotDeployed(address implementation);
    /// @notice The proxy doesn't point at the configured implementation after the upgrade
    error UpgradeFailed(address expected, address actual);

    struct Config {
        ButteredBread butteredBread;
        IButteredBreadProxyAdmin proxyAdmin;
        address implementation;
        address lp;
        uint256 factor;
        address[] holders;
    }

    /// @notice Deploy the `ButteredBread` implementation the batch upgrades to
    function deployImplementation() external returns (address implementation) {
        vm.startBroadcast();
        implementation = address(new ButteredBread());
        vm.stopBroadcast();

        console2.log("ButteredBread implementation deployed at:", implementation);
        console2.log("Set _implementation in", configPath);
    }

    /// @notice Validate the config, simulate the batch as the Safe and write the Safe Transaction Builder file
    /// @dev With `_implementation` left at zero, simulates against a local copy and writes no file
    function run() external {
        Config memory config = loadConfig();
        bool deployed = config.implementation != address(0);

        if (!deployed) {
            config.implementation = address(new ButteredBread());
            console2.log("_implementation not set: simulating with a local copy, no Safe file written");
        }

        address safe = checkPreconditions(config);
        applyBatch(config);
        checkResult(config);
        checkFullWithdrawals(config);

        console2.log("Safe:", safe);
        console2.log(string.concat("Simulation passed for holders: ", vm.toString(config.holders.length)));

        (address[2] memory targets, bytes[2] memory data) = batch(config);
        for (uint256 i; i < 2; ++i) {
            console2.log(string.concat("Transaction ", vm.toString(i + 1), " to: ", vm.toString(targets[i])));
            console2.logBytes(data[i]);
        }

        if (deployed) {
            vm.createDir(batchDir, true);
            vm.writeFile(batchPath, safeBatchJson(targets, data));
            console2.log("Safe Transaction Builder file:", batchPath);
        }
    }

    /// @notice Read the contracts, LP, factor and holder list from the config file
    function loadConfig() public view returns (Config memory config) {
        string memory json = vm.readFile(configPath);
        config.butteredBread = ButteredBread(json.readAddress("._butteredBread"));
        config.proxyAdmin = IButteredBreadProxyAdmin(json.readAddress("._proxyAdmin"));
        config.implementation = json.readAddress("._implementation");
        config.lp = json.readAddress("._lp");
        config.factor = json.readUint("._factor");
        config.holders = json.readAddressArray("._holders");
    }

    /// @notice The two calls of the batch, in order: upgrade the proxy, then change the factor
    function batch(Config memory config) public pure returns (address[2] memory targets, bytes[2] memory data) {
        targets[0] = address(config.proxyAdmin);
        data[0] = abi.encodeCall(
            IButteredBreadProxyAdmin.upgradeAndCall, (address(config.butteredBread), config.implementation, "")
        );
        targets[1] = address(config.butteredBread);
        data[1] = abi.encodeCall(ButteredBread.modifyScalingFactor, (config.lp, config.factor, config.holders));
    }

    /// @notice Revert unless the batch can run as configured; returns the Safe that must send it
    function checkPreconditions(Config memory config) public view returns (address safe) {
        checkHolderList(config);

        if (config.implementation.code.length == 0) revert ImplementationNotDeployed(config.implementation);

        safe = config.butteredBread.owner();
        address adminOwner = config.proxyAdmin.owner();
        if (safe != adminOwner) revert OwnerMismatch(safe, adminOwner);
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

    /// @notice Simulate the batch as the owner of both contracts (cheatcodes; never broadcast)
    function applyBatch(Config memory config) public {
        address safe = config.butteredBread.owner();
        (address[2] memory targets, bytes[2] memory data) = batch(config);

        for (uint256 i; i < 2; ++i) {
            vm.prank(safe);
            (bool success, bytes memory result) = targets[i].call(data[i]);
            if (!success) {
                assembly {
                    revert(add(result, 32), mload(result))
                }
            }
        }

        address actual = address(uint160(uint256(vm.load(address(config.butteredBread), IMPLEMENTATION_SLOT))));
        if (actual != config.implementation) revert UpgradeFailed(config.implementation, actual);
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

    /// @notice Revert unless every holder, on their own, can withdraw their whole LP balance and is left with nothing
    /// @dev Each withdrawal is rolled back, so the state after this call is the state before it
    function checkFullWithdrawals(Config memory config) public {
        for (uint256 i; i < config.holders.length; ++i) {
            address holder = config.holders[i];
            uint256 staked = config.butteredBread.accountToLPBalance(holder, config.lp);
            if (staked == 0) continue;

            uint256 snapshot = IVmStateSnapshots(address(vm)).snapshotState();
            vm.prank(holder);
            try config.butteredBread.withdraw(config.lp, staked) {
                if (config.butteredBread.balanceOf(holder) != 0) revert CannotWithdrawInFull(holder);
            } catch {
                revert CannotWithdrawInFull(holder);
            }
            IVmStateSnapshots(address(vm)).revertToState(snapshot);
        }
    }

    /// @notice Safe Transaction Builder batch file for the two calls
    function safeBatchJson(address[2] memory targets, bytes[2] memory data) public view returns (string memory) {
        string memory transactions;
        for (uint256 i; i < 2; ++i) {
            transactions = string.concat(
                transactions,
                i == 0 ? "" : ",",
                '{"to":"',
                vm.toString(targets[i]),
                '","value":"0","data":"',
                vm.toString(data[i]),
                '","contractMethod":null,"contractInputsValues":null}'
            );
        }

        return string.concat(
            '{"version":"1.0","chainId":"',
            vm.toString(block.chainid),
            '","createdAt":',
            vm.toString(block.timestamp * 1000),
            ',"meta":{"name":"Upgrade ButteredBread and set the BREAD/WXDAI scaling factor (#217)",',
            '"description":"1. ProxyAdmin.upgradeAndCall(ButteredBread, new implementation). ',
            "2. ButteredBread.modifyScalingFactor(LP, factor, holders). Simulated at block ",
            vm.toString(block.number),
            '."},"transactions":[',
            transactions,
            "]}"
        );
    }
}
