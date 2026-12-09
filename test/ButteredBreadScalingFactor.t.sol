// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ButteredBread} from "src/ButteredBread.sol";
import {SetButteredBreadScalingFactor} from "script/ops/SetButteredBreadScalingFactor.s.sol";

/// @dev `ProxyAdmin` owning the live ButteredBread proxy
address constant BUTTERED_BREAD_PROXY_ADMIN = 0x671180547cD5AAaedEf2B087d3d7Ed9166AfceB6;

interface IButteredBreadProxyAdmin {
    function owner() external view returns (address);
    function upgradeAndCall(address proxy, address implementation, bytes memory data) external payable;
}

/**
 * @notice Replays the #217 scaling factor change against the live ButteredBread proxy
 * @dev Forks Gnosis at the block the holder list in `script/ops/config/butteredBreadScalingFactor.json` was taken,
 *  so refreshing the list means updating `_snapshotBlock` in the same file
 */
contract ButteredBreadScalingFactorForkTest is Test {
    using stdJson for string;

    SetButteredBreadScalingFactor public script;
    ButteredBread public bb;
    IERC20 public lp;

    function setUp() public {
        string memory json = vm.readFile("./script/ops/config/butteredBreadScalingFactor.json");
        vm.createSelectFork(vm.rpcUrl("gnosis"), json.readUint("._snapshotBlock"));

        script = new SetButteredBreadScalingFactor();
        SetButteredBreadScalingFactor.Config memory config = script.loadConfig();
        bb = config.butteredBread;
        lp = IERC20(config.lp);
    }

    function _applyConfiguredFactor(SetButteredBreadScalingFactor.Config memory _config) internal {
        vm.prank(bb.owner());
        bb.modifyScalingFactor(address(lp), _config.factor, _config.holders);
    }

    /// @dev The configured list must cover every LP token the contract holds at the snapshot block
    function testHolderListCoversAllLiquidity() public view {
        script.checkHolderList(script.loadConfig());
    }

    /// @dev Leaving out any holder with a balance must stop the script before anything is sent
    function testIncompleteHolderListReverts() public {
        SetButteredBreadScalingFactor.Config memory config = script.loadConfig();

        address[] memory partialHolders = new address[](config.holders.length - 1);
        for (uint256 i = 1; i < config.holders.length; ++i) {
            partialHolders[i - 1] = config.holders[i];
        }
        config.holders = partialHolders;

        uint256 listed;
        for (uint256 i; i < partialHolders.length; ++i) {
            listed += bb.accountToLPBalance(partialHolders[i], address(lp));
        }

        vm.expectRevert(
            abi.encodeWithSelector(
                SetButteredBreadScalingFactor.IncompleteHolderList.selector, listed, lp.balanceOf(address(bb))
            )
        );
        script.checkHolderList(config);
    }

    /// @dev After the change every holder holds `lpBalance * factor / 100`, and nothing else moves
    function testConfiguredFactorResyncsEveryHolder() public {
        SetButteredBreadScalingFactor.Config memory config = script.loadConfig();
        uint256 lpHeldBefore = lp.balanceOf(address(bb));

        _applyConfiguredFactor(config);

        assertEq(bb.scalingFactors(address(lp)), config.factor);
        assertEq(lp.balanceOf(address(bb)), lpHeldBefore);
        script.checkResult(config);

        uint256 expectedSupply = lpHeldBefore * config.factor / bb.FIXED_POINT_PERCENT();
        assertApproxEqAbs(bb.totalSupply(), expectedSupply, config.holders.length * script.MAX_ROUNDING_SHORTFALL());
        assertLe(bb.totalSupply(), expectedSupply);
    }

    /// @dev Once the proxy runs this repository's implementation, every holder can still exit in full
    function testEveryHolderCanWithdrawAfterChange() public {
        SetButteredBreadScalingFactor.Config memory config = script.loadConfig();
        _applyConfiguredFactor(config);

        IButteredBreadProxyAdmin proxyAdmin = IButteredBreadProxyAdmin(BUTTERED_BREAD_PROXY_ADMIN);
        address implementation = address(new ButteredBread());
        vm.prank(proxyAdmin.owner());
        proxyAdmin.upgradeAndCall(address(bb), implementation, "");

        for (uint256 i; i < config.holders.length; ++i) {
            address holder = config.holders[i];
            uint256 staked = bb.accountToLPBalance(holder, address(lp));
            uint256 walletBefore = lp.balanceOf(holder);

            vm.prank(holder);
            bb.withdraw(address(lp), staked);

            assertEq(bb.accountToLPBalance(holder, address(lp)), 0);
            assertEq(bb.balanceOf(holder), 0);
            assertEq(lp.balanceOf(holder), walletBefore + staked);
        }

        assertEq(lp.balanceOf(address(bb)), 0);
    }
}
