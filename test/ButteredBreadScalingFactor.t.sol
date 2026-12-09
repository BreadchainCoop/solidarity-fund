// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ButteredBread} from "src/ButteredBread.sol";
import {ICurveStableSwap} from "src/interfaces/ICurveStableSwap.sol";
import {GNOSIS_BREAD, GNOSIS_XDAI} from "script/Constants.s.sol";
import {SetButteredBreadScalingFactor} from "script/ops/SetButteredBreadScalingFactor.s.sol";

/**
 * @notice Replays the #217 Safe batch (upgrade ButteredBread, then change the scaling factor) against the live proxy
 * @dev Forks Gnosis at the latest block, so these tests check the holder list in
 *  `script/ops/config/butteredBreadScalingFactor.json` against the chain as it is now. A failure in
 *  `testHolderListCoversAllLiquidity` means the list has to be rebuilt before the batch is sent.
 *  Until `_implementation` is set in the config, a local copy of this repository's implementation stands in for it.
 */
contract ButteredBreadScalingFactorForkTest is Test {
    using stdJson for string;

    SetButteredBreadScalingFactor public script;
    SetButteredBreadScalingFactor.Config internal config;
    ButteredBread public bb;
    ICurveStableSwap public lp;
    address public safe;

    address public constant NEWCOMER = address(0xB0B);
    address public constant LATECOMER = address(0x1A7E);

    function setUp() public {
        vm.createSelectFork(vm.rpcUrl("gnosis"));

        script = new SetButteredBreadScalingFactor();
        config = script.loadConfig();
        if (config.implementation.code.length == 0) config.implementation = address(new ButteredBread());

        bb = config.butteredBread;
        lp = ICurveStableSwap(config.lp);
        safe = bb.owner();
    }

    function _liveImplementation() internal view returns (address) {
        return address(uint160(uint256(vm.load(address(bb), script.IMPLEMENTATION_SLOT()))));
    }

    function _expectedWeight(address _account) internal view returns (uint256) {
        return bb.accountToLPBalance(_account, address(lp)) * config.factor / bb.FIXED_POINT_PERCENT();
    }

    /// @dev Mint LP tokens for `_account` by adding equal BREAD and WXDAI to the pool, and approve ButteredBread
    function _addLiquidity(address _account, uint256 _amountEach) internal returns (uint256 minted) {
        deal(GNOSIS_BREAD, _account, _amountEach);
        deal(GNOSIS_XDAI, _account, _amountEach);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = _amountEach;
        amounts[1] = _amountEach;

        vm.startPrank(_account);
        IERC20(GNOSIS_BREAD).approve(address(lp), type(uint256).max);
        IERC20(GNOSIS_XDAI).approve(address(lp), type(uint256).max);
        minted = lp.add_liquidity(amounts, 1);
        lp.approve(address(bb), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev The configured list must cover every LP token the contract holds right now
    function testHolderListCoversAllLiquidity() public view {
        script.checkHolderList(config);
    }

    /// @dev Leaving out any holder with a balance must stop the script before anything is sent
    function testIncompleteHolderListReverts() public {
        SetButteredBreadScalingFactor.Config memory c = config;

        address[] memory partialHolders = new address[](c.holders.length - 1);
        for (uint256 i = 1; i < c.holders.length; ++i) {
            partialHolders[i - 1] = c.holders[i];
        }
        c.holders = partialHolders;

        uint256 listed;
        for (uint256 i; i < partialHolders.length; ++i) {
            listed += bb.accountToLPBalance(partialHolders[i], address(lp));
        }

        vm.expectRevert(
            abi.encodeWithSelector(
                SetButteredBreadScalingFactor.IncompleteHolderList.selector, listed, lp.balanceOf(address(bb))
            )
        );
        script.checkHolderList(c);
    }

    /// @dev One Safe owns both ButteredBread and its ProxyAdmin, so a single batch can do both steps
    function testBothStepsHaveTheSameOwner() public view {
        assertEq(script.checkPreconditions(config), config.proxyAdmin.owner());
    }

    /// @dev Why the upgrade goes first: on the live implementation, the factor change alone leaves holders unable
    ///  to withdraw in full. Skipped once the proxy already runs the configured implementation.
    function testFactorChangeAloneLeavesHoldersUnableToExit() public {
        vm.skip(_liveImplementation() == config.implementation);

        vm.prank(safe);
        bb.modifyScalingFactor(address(lp), config.factor, config.holders);

        try script.checkFullWithdrawals(config) {
            fail();
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), SetButteredBreadScalingFactor.CannotWithdrawInFull.selector);
        }
    }

    /// @dev The upgrade step on its own changes no balance, weight, delegate, owner or setting
    function testUpgradeKeepsState() public {
        address[] memory holders = config.holders;
        uint256[] memory staked = new uint256[](holders.length);
        uint256[] memory weight = new uint256[](holders.length);
        address[] memory delegatee = new address[](holders.length);
        for (uint256 i; i < holders.length; ++i) {
            staked[i] = bb.accountToLPBalance(holders[i], address(lp));
            weight[i] = bb.balanceOf(holders[i]);
            delegatee[i] = bb.delegates(holders[i]);
        }
        uint256 supply = bb.totalSupply();
        uint256 factor = bb.scalingFactors(address(lp));
        address bread = address(bb.bread());

        vm.prank(safe);
        config.proxyAdmin.upgradeAndCall(address(bb), config.implementation, "");

        assertEq(_liveImplementation(), config.implementation);
        assertEq(bb.owner(), safe);
        assertEq(address(bb.bread()), bread);
        assertEq(bb.scalingFactors(address(lp)), factor);
        assertTrue(bb.allowlistedLPs(address(lp)));
        assertEq(bb.totalSupply(), supply);
        assertEq(bb.name(), "ButteredBread");
        assertEq(bb.symbol(), "BB");
        for (uint256 i; i < holders.length; ++i) {
            assertEq(bb.accountToLPBalance(holders[i], address(lp)), staked[i]);
            assertEq(bb.balanceOf(holders[i]), weight[i]);
            assertEq(bb.delegates(holders[i]), delegatee[i]);
        }
    }

    /// @dev After the batch every holder holds `lpBalance * factor / 100`, and no LP moves
    function testBatchResyncsEveryHolder() public {
        uint256 lpHeldBefore = lp.balanceOf(address(bb));

        script.applyBatch(config);

        assertEq(bb.scalingFactors(address(lp)), config.factor);
        assertEq(lp.balanceOf(address(bb)), lpHeldBefore);
        script.checkResult(config);

        uint256 expectedSupply = lpHeldBefore * config.factor / bb.FIXED_POINT_PERCENT();
        assertLe(bb.totalSupply(), expectedSupply);
        assertApproxEqAbs(bb.totalSupply(), expectedSupply, config.holders.length * script.MAX_ROUNDING_SHORTFALL());
    }

    /// @dev After the batch every holder can exit in full, one after another, until the contract holds no LP
    function testEveryHolderCanExitAfterBatch() public {
        script.applyBatch(config);
        script.checkFullWithdrawals(config);

        address[] memory holders = config.holders;
        for (uint256 i; i < holders.length; ++i) {
            uint256 staked = bb.accountToLPBalance(holders[i], address(lp));
            uint256 walletBefore = lp.balanceOf(holders[i]);

            vm.prank(holders[i]);
            bb.withdraw(address(lp), staked);

            assertEq(bb.accountToLPBalance(holders[i], address(lp)), 0);
            assertEq(bb.balanceOf(holders[i]), 0);
            assertEq(lp.balanceOf(holders[i]), walletBefore + staked);
        }

        assertEq(lp.balanceOf(address(bb)), 0);
    }

    /// @dev After the batch holders can take part of their LP out, put it back and exit, staying at `LP * factor`
    function testHoldersMoveInAndOutAfterBatch() public {
        script.applyBatch(config);

        address[] memory holders = config.holders;
        for (uint256 i; i < holders.length; ++i) {
            address holder = holders[i];
            uint256 staked = bb.accountToLPBalance(holder, address(lp));
            uint256 part = staked / 3 == 0 ? staked : staked / 3;

            vm.startPrank(holder);
            lp.approve(address(bb), type(uint256).max);

            bb.withdraw(address(lp), part);
            assertLe(bb.balanceOf(holder), _expectedWeight(holder));
            assertApproxEqAbs(bb.balanceOf(holder), _expectedWeight(holder), script.MAX_ROUNDING_SHORTFALL());

            bb.deposit(address(lp), part);
            assertLe(bb.balanceOf(holder), _expectedWeight(holder));
            assertApproxEqAbs(bb.balanceOf(holder), _expectedWeight(holder), script.MAX_ROUNDING_SHORTFALL());
            assertGe(bb.getVotes(bb.delegates(holder)), bb.balanceOf(holder));

            bb.withdraw(address(lp), staked);
            vm.stopPrank();

            assertEq(bb.balanceOf(holder), 0);
        }
    }

    /// @dev A new depositor after the batch gets exactly `LP * factor` through odd-sized deposits and withdrawals
    function testNewDepositorAfterBatch() public {
        script.applyBatch(config);
        uint256 minted = _addLiquidity(NEWCOMER, 100 ether);

        uint256[6] memory amounts = [uint256(1), 333, minted / 3, 7, minted / 5, 1];
        bool[6] memory isDeposit = [true, true, true, false, false, false];

        vm.startPrank(NEWCOMER);
        for (uint256 i; i < amounts.length; ++i) {
            if (isDeposit[i]) bb.deposit(address(lp), amounts[i]);
            else bb.withdraw(address(lp), amounts[i]);

            assertEq(bb.balanceOf(NEWCOMER), _expectedWeight(NEWCOMER));
            assertGe(bb.getVotes(bb.delegates(NEWCOMER)), bb.balanceOf(NEWCOMER));
        }

        bb.withdraw(address(lp), bb.accountToLPBalance(NEWCOMER, address(lp)));
        vm.stopPrank();

        assertEq(bb.balanceOf(NEWCOMER), 0);
        assertEq(lp.balanceOf(NEWCOMER), minted);
    }

    /// @dev Someone who deposits after the holder list was built is left out of the batch, stays on the old factor,
    ///  and catches up on their next deposit or withdrawal, after which they can still exit in full
    function testLatecomerLeftOutOfListCatchesUp() public {
        uint256 minted = _addLiquidity(LATECOMER, 50 ether);
        vm.prank(LATECOMER);
        bb.deposit(address(lp), minted);
        uint256 oldFactor = bb.scalingFactors(address(lp));

        script.applyBatch(config);

        assertEq(bb.balanceOf(LATECOMER), minted * oldFactor / bb.FIXED_POINT_PERCENT());

        vm.startPrank(LATECOMER);
        bb.withdraw(address(lp), 1);
        assertEq(bb.balanceOf(LATECOMER), _expectedWeight(LATECOMER));

        bb.withdraw(address(lp), minted - 1);
        vm.stopPrank();

        assertEq(bb.balanceOf(LATECOMER), 0);
        assertEq(lp.balanceOf(LATECOMER), minted);
    }

    /// @dev The Safe Transaction Builder file holds exactly the two calls of the batch, in order, on Gnosis
    function testSafeBatchFileMatchesBatch() public view {
        (address[2] memory targets, bytes[2] memory data) = script.batch(config);
        string memory json = script.safeBatchJson(targets, data);

        assertEq(json.readString(".chainId"), "100");
        assertEq(json.readAddress(".transactions[0].to"), address(config.proxyAdmin));
        assertEq(json.readBytes(".transactions[0].data"), data[0]);
        assertEq(json.readString(".transactions[0].value"), "0");
        assertEq(json.readAddress(".transactions[1].to"), address(bb));
        assertEq(json.readBytes(".transactions[1].data"), data[1]);
        assertEq(json.readString(".transactions[1].value"), "0");
        assertFalse(vm.keyExistsJson(json, ".transactions[2]"));
    }
}
