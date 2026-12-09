// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import "script/Constants.s.sol";
import "forge-std/StdJson.sol";
import "forge-std/StdUtils.sol";
import {Test} from "forge-std/Test.sol";
import {StdStorage, stdStorage} from "forge-std/StdStorage.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {IBread} from "bread-token/src/interfaces/IBread.sol";

import {ButteredBread, IButteredBread} from "src/ButteredBread.sol";
import {ICurveStableSwap} from "src/interfaces/ICurveStableSwap.sol";
import {IERC20Votes} from "src/interfaces/IERC20Votes.sol";
import {YieldDistributorTestWrapper} from "src/test/YieldDistributorTestWrapper.sol";
import {YieldDistributor, IYieldDistributor} from "src/YieldDistributor.sol";

uint256 constant XDAI_FACTOR = 700; // 700% scaling factor; 7X
uint256 constant TOKEN_AMOUNT = 1000 ether;
address constant TEST_ADDR = address(0x69);

contract ButteredBreadTest is Test {
    ButteredBread public bb;
    ICurveStableSwap public curvePoolXdai;

    uint256 public fixedPointPercent;
    address[] public userList;
    YieldDistributorTestWrapper public yieldDistributor;
    string public deployConfigPath = string(bytes("./test/test_deploy.json"));
    string config_data = vm.readFile(deployConfigPath);
    bytes projectsRaw = stdJson.parseRaw(config_data, "._projects");
    address[] projects = abi.decode(projectsRaw, (address[]));
    uint256 _blocktime = stdJson.readUint(config_data, "._blocktime");
    uint256 _maxPoints = stdJson.readUint(config_data, "._maxPoints");
    uint256 _precision = stdJson.readUint(config_data, "._precision");
    uint256 _minVotingAmount = stdJson.readUint(config_data, "._minVotingAmount");
    uint256 _cycleLength = stdJson.readUint(config_data, "._cycleLength");
    uint256 _minHoldingDuration = stdJson.readUint(config_data, "._minHoldingDuration");
    uint256 _lastClaimedBlockNumber = stdJson.readUint(config_data, "._lastClaimedBlockNumber");
    uint256 _yieldFixedSplitDivisor = stdJson.readUint(config_data, "._yieldFixedSplitDivisor");

    function setUp() public virtual {
        vm.createSelectFork(vm.rpcUrl("gnosis"));
        curvePoolXdai = ICurveStableSwap(GNOSIS_CURVE_POOL_XDAI_BREAD);

        address[] memory _liquidityPools = new address[](1);
        _liquidityPools[0] = address(curvePoolXdai);

        uint256[] memory _scalingFactors = new uint256[](1);
        _scalingFactors[0] = XDAI_FACTOR;

        IButteredBread.InitData memory initData = IButteredBread.InitData({
            breadToken: GNOSIS_BREAD,
            liquidityPools: _liquidityPools,
            scalingFactors: _scalingFactors,
            name: "ButteredBread",
            symbol: "BB"
        });

        bytes memory implementationData = abi.encodeWithSelector(ButteredBread.initialize.selector, initData);

        address bbImplementation = address(new ButteredBread());
        bb = ButteredBread(
            address(new TransparentUpgradeableProxy(bbImplementation, address(this), implementationData))
        );

        fixedPointPercent = bb.FIXED_POINT_PERCENT();

        vm.label(address(bb), "ButteredBread");
        vm.label(GNOSIS_CURVE_POOL_XDAI_BREAD, "CurveLP_XDAI_BREAD");

        userList.push(ALICE);

        YieldDistributorTestWrapper yieldDistributorImplementation = new YieldDistributorTestWrapper();
        address[] memory projects1 = new address[](1);
        projects1[0] = address(this);
        bytes memory ydinitData = abi.encodeWithSelector(
            YieldDistributor.initialize.selector,
            address(GNOSIS_BREAD),
            address(bb),
            _precision,
            _maxPoints,
            _cycleLength,
            _yieldFixedSplitDivisor,
            _lastClaimedBlockNumber,
            projects1,
            address(this)
        );
        yieldDistributor = YieldDistributorTestWrapper(
            address(new TransparentUpgradeableProxy(address(yieldDistributorImplementation), address(this), ydinitData))
        );
    }

    function _helperAddLiquidity(address _account, uint256 _amountT0, uint256 _amountT1) internal {
        uint256 min_lp_mint = 1;

        deal(GNOSIS_BREAD, _account, _amountT0);
        deal(GNOSIS_XDAI, _account, _amountT1);

        uint256[] memory liquidityAmounts = new uint256[](2);
        liquidityAmounts[0] = _amountT0;
        liquidityAmounts[1] = _amountT1;

        vm.startPrank(_account);
        IERC20(GNOSIS_XDAI).approve(GNOSIS_CURVE_POOL_XDAI_BREAD, type(uint256).max);
        IERC20(GNOSIS_BREAD).approve(GNOSIS_CURVE_POOL_XDAI_BREAD, type(uint256).max);
        curvePoolXdai.add_liquidity(liquidityAmounts, min_lp_mint);
        curvePoolXdai.approve(address(bb), type(uint256).max);
        vm.stopPrank();
    }
}

contract ButteredBreadTest_MetaData is ButteredBreadTest {
    function testCurvePoolXdaiBread() public {
        assertEq(curvePoolXdai.name(), "BREAD / WXDAI");
        assertEq(curvePoolXdai.symbol(), "BUTTER");
    }

    function testButteredBread() public view {
        assertEq(bb.name(), "ButteredBread");
        assertEq(bb.symbol(), "BB");
    }
}

contract ButteredBreadTest_Unit is ButteredBreadTest {
    function setUp() public virtual override {
        super.setUp();
        _helperAddLiquidity(ALICE, TOKEN_AMOUNT, TOKEN_AMOUNT);
    }

    function testGotButter() public view {
        assertGt(curvePoolXdai.balanceOf(ALICE), TOKEN_AMOUNT * 3 / 2);
    }

    function testAccessControlForLp() public {
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, curvePoolXdai.balanceOf(ALICE));
    }

    function testAccessControlForLpRevert() public {
        deal(GNOSIS_BREAD, ALICE, TOKEN_AMOUNT);
        vm.prank(ALICE);
        vm.expectRevert();
        bb.deposit(GNOSIS_BREAD, TOKEN_AMOUNT);
    }

    function testAccessControlForOwner() public {
        address[] memory emptyList = new address[](0);
        bb.modifyScalingFactor(TEST_ADDR, XDAI_FACTOR, emptyList);
        bb.modifyAllowList(TEST_ADDR, true);
        assertTrue(bb.allowlistedLPs(TEST_ADDR));
    }

    function testAccessControlForOwnerRevert() public {
        address[] memory emptyList = new address[](0);
        bb.modifyScalingFactor(TEST_ADDR, XDAI_FACTOR, emptyList);

        vm.prank(ALICE);
        vm.expectRevert();
        bb.modifyAllowList(TEST_ADDR, true);
        assertFalse(bb.allowlistedLPs(TEST_ADDR));
    }

    function testAccessControlForOwnerRevertUnset() public {
        vm.expectRevert();
        bb.modifyAllowList(TEST_ADDR, true);
        assertFalse(bb.allowlistedLPs(TEST_ADDR));
    }

    function testDeposit() public {
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(curvePoolXdai.balanceOf(address(bb)), 0);

        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(curvePoolXdai.balanceOf(ALICE), 0);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), depositAmount);
        assertEq(curvePoolXdai.balanceOf(address(bb)), depositAmount);
    }

    function testWithdraw() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(curvePoolXdai.balanceOf(ALICE), 0);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), depositAmount);
        assertEq(curvePoolXdai.balanceOf(address(bb)), depositAmount);

        vm.prank(ALICE);
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(curvePoolXdai.balanceOf(ALICE), depositAmount);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(curvePoolXdai.balanceOf(address(bb)), 0);
    }

    function testWithdrawRevertAccessControl() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(curvePoolXdai.balanceOf(ALICE), 0);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), depositAmount);
        assertEq(curvePoolXdai.balanceOf(address(bb)), depositAmount);

        vm.prank(BOBBY);
        vm.expectRevert();
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);
    }

    function testWithdrawRevertOverdraw() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(curvePoolXdai.balanceOf(ALICE), 0);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), depositAmount);
        assertEq(curvePoolXdai.balanceOf(address(bb)), depositAmount);

        vm.prank(ALICE);
        vm.expectRevert();
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount + 1);
    }

    function testMintScalingFactor() public {
        assertEq(bb.scalingFactors(GNOSIS_CURVE_POOL_XDAI_BREAD), XDAI_FACTOR);

        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        uint256 scaledMintAmount = depositAmount * XDAI_FACTOR / fixedPointPercent;

        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(bb.balanceOf(ALICE), scaledMintAmount);
    }

    function testBurnScalingFactor() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        uint256 scaledBurnAmount = depositAmount * XDAI_FACTOR / fixedPointPercent;

        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(bb.balanceOf(ALICE), scaledBurnAmount);

        vm.prank(ALICE);
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(bb.balanceOf(ALICE), 0);
    }

    function testBurnScalingFactorWithUpdatedScalingFactor() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        uint256 scaledBurnAmount = depositAmount * XDAI_FACTOR / fixedPointPercent;

        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(bb.balanceOf(ALICE), scaledBurnAmount);
        bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, 1000, userList);

        vm.prank(ALICE);
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);

        assertEq(bb.balanceOf(ALICE), 0);
    }

    function testBurnScalingFactorWithUpdatedScalingFactorPartialAmount() public {
        uint256 depositAmount = curvePoolXdai.balanceOf(ALICE);
        uint256 scaledBurnAmount = depositAmount * XDAI_FACTOR / fixedPointPercent;

        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);
        assertEq(bb.balanceOf(ALICE), scaledBurnAmount);

        uint256 updatedScalingFactor = 1000;
        bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, updatedScalingFactor, userList);

        uint256 quaterWithdraw = depositAmount / 4;
        vm.prank(ALICE);
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, quaterWithdraw);

        uint256 adjustedVotingWeight =
            ((depositAmount * updatedScalingFactor) - (quaterWithdraw * updatedScalingFactor)) / fixedPointPercent;
        assertEq(bb.balanceOf(ALICE), adjustedVotingWeight);
    }

    function testModifyScalingFactorEmitsEvent() public {
        address lp = GNOSIS_CURVE_POOL_XDAI_BREAD;
        uint256 oldFactor = bb.scalingFactors(lp);
        uint256 newFactor = oldFactor + 50;

        vm.expectEmit(true, false, false, true);
        emit IButteredBread.ScalingFactorModified(lp, oldFactor, newFactor);

        bb.modifyScalingFactor(lp, newFactor, userList);

        assertEq(bb.scalingFactors(lp), newFactor);
    }

    function testTransferRevertFuzzy(address _receiver) public {
        vm.assume(_receiver != address(0));
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, curvePoolXdai.balanceOf(ALICE));

        uint256 bbBalance = bb.balanceOf(ALICE);
        assertGt(bbBalance, 0);

        vm.expectRevert();
        bb.transfer(_receiver, bbBalance);
    }

    function testTransferFromRevertFuzzy(address _operator, address _receiver) public {
        vm.assume(_operator != address(0));
        vm.assume(_receiver != address(0));
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, curvePoolXdai.balanceOf(ALICE));

        uint256 bbBalance = bb.balanceOf(ALICE);
        assertGt(bbBalance, 0);
        bb.approve(_operator, bbBalance);
        vm.stopPrank();

        vm.prank(_operator);
        vm.expectRevert();
        bb.transferFrom(ALICE, _receiver, bbBalance);
    }
}

contract ButteredBreadTest_Fuzz is ButteredBreadTest {
    struct Scenario {
        uint256 deposit;
        uint256 withdrawal;
        uint256 initialFactor;
        uint256 updatedFactor;
    }

    modifier happyPath(Scenario memory _s) {
        // scaling factor range of 1X - 100X
        _s.initialFactor = bound(_s.initialFactor, 100, 100_000);
        _s.updatedFactor = bound(_s.updatedFactor, 100, 100_000);

        _s.deposit = bound(_s.deposit, 1 ether, 10_000 ether);
        vm.assume(_s.withdrawal <= _s.deposit);
        vm.assume(_s.withdrawal > 1 ether / 2);

        deal(GNOSIS_CURVE_POOL_XDAI_BREAD, ALICE, _s.deposit);
        vm.prank(ALICE);
        curvePoolXdai.approve(address(bb), _s.deposit);

        bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.initialFactor, userList);

        assertEq(bb.scalingFactors(GNOSIS_CURVE_POOL_XDAI_BREAD), _s.initialFactor);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(curvePoolXdai.balanceOf(ALICE), _s.deposit);
        _;
    }

    function testDepositAndMint(Scenario memory _s) public happyPath(_s) {
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.deposit);

        assertEq(bb.balanceOf(ALICE), _s.deposit * _s.initialFactor / fixedPointPercent);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), _s.deposit);
        assertEq(curvePoolXdai.balanceOf(ALICE), 0);
    }

    function testWithdrawAndBurn(Scenario memory _s) public happyPath(_s) {
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.deposit);

        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), _s.deposit);
        assertEq(curvePoolXdai.balanceOf(ALICE), 0);

        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.withdrawal);

        uint256 remainingBalance = _s.deposit - _s.withdrawal;
        /// @dev the burn is the difference of scaled balances, so the holding always matches the scaled remainder
        assertEq(bb.balanceOf(ALICE), remainingBalance * _s.initialFactor / fixedPointPercent);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), remainingBalance);
        assertEq(curvePoolXdai.balanceOf(ALICE), _s.withdrawal);
    }

    function testWithdrawAndBurnWithUpdatedScalingFactor(Scenario memory _s) public happyPath(_s) {
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.deposit);

        uint256 initDeposit = bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(initDeposit, _s.deposit);
        assertEq(bb.balanceOf(ALICE), _s.deposit * _s.initialFactor / fixedPointPercent);
        assertEq(curvePoolXdai.balanceOf(ALICE), 0);

        bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.updatedFactor, userList);

        vm.prank(ALICE);
        bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.withdrawal);

        uint256 maxDelta = 1;
        /// @dev accuracy within 1 wei
        assertApproxEqAbs(
            bb.balanceOf(ALICE),
            (_s.deposit * _s.updatedFactor / fixedPointPercent)
                - (_s.withdrawal * _s.updatedFactor / fixedPointPercent),
            maxDelta
        );

        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), _s.deposit - _s.withdrawal);
        assertEq(curvePoolXdai.balanceOf(ALICE), _s.withdrawal);
    }

    function testModifyScalingFactorAndSync(Scenario memory _s) public happyPath(_s) {
        vm.assume(_s.deposit % 2 == 0);

        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.deposit / 2);
        /// @dev deposit twice to check non-duplication of depositors array
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.deposit / 2);
        vm.stopPrank();

        uint256 doubleDeposit = _s.deposit * 2;
        deal(GNOSIS_CURVE_POOL_XDAI_BREAD, BOBBY, doubleDeposit);

        vm.startPrank(BOBBY);
        curvePoolXdai.approve(address(bb), doubleDeposit);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, doubleDeposit);
        vm.stopPrank();

        /// @dev accuracy within 1 or 2 wei (due to fixed point division in test setup)
        uint256 maxDelta = 1;
        uint256 maxDeltaDouble = 2;
        assertApproxEqAbs(bb.balanceOf(ALICE), _s.deposit * _s.initialFactor / fixedPointPercent, maxDeltaDouble);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), _s.deposit);
        assertEq(bb.balanceOf(BOBBY), doubleDeposit * _s.initialFactor / fixedPointPercent);
        assertEq(bb.accountToLPBalance(BOBBY, GNOSIS_CURVE_POOL_XDAI_BREAD), doubleDeposit);

        userList.push(BOBBY);
        bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, _s.updatedFactor, userList);

        /// @dev accuracy within 1 wei
        assertApproxEqAbs(bb.balanceOf(ALICE), _s.deposit * _s.updatedFactor / fixedPointPercent, maxDeltaDouble);
        assertApproxEqAbs(bb.balanceOf(BOBBY), doubleDeposit * _s.updatedFactor / fixedPointPercent, maxDelta);
    }

    function testAccessControlForOwner(address _attacker, address _contract, bool _allow) public {
        vm.assume(_attacker != address(this));
        vm.prank(_attacker);
        vm.expectRevert();
        bb.modifyAllowList(_contract, _allow);
    }

    function testAccessControlOnNonExistent(address _contract) public {
        vm.assume(_contract != GNOSIS_CURVE_POOL_XDAI_BREAD);
        vm.expectRevert();
        bb.modifyScalingFactor(_contract, 69, userList);
    }
}

contract ButteredBreadTest_Delegation is ButteredBreadTest {
    uint256 public constant BOBBY_AMOUNT = TOKEN_AMOUNT / 2;
    address public constant DELEGATEE = address(0x420);
    address public constant ZERO_ADDR = address(0);

    function setUp() public virtual override {
        super.setUp();
        _helperAddLiquidity(ALICE, TOKEN_AMOUNT, TOKEN_AMOUNT);
        _helperAddLiquidity(BOBBY, BOBBY_AMOUNT, BOBBY_AMOUNT);

        vm.prank(ALICE);
        IERC20Votes(GNOSIS_BREAD).delegate(ALICE);

        vm.prank(BOBBY);
        IERC20Votes(GNOSIS_BREAD).delegate(DELEGATEE);
    }

    function testSetup() public view {
        assertGt(curvePoolXdai.balanceOf(ALICE), TOKEN_AMOUNT);
        assertGt(curvePoolXdai.balanceOf(BOBBY), BOBBY_AMOUNT);
    }

    function testDelegation() public {
        vm.prank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT);

        vm.prank(BOBBY);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, BOBBY_AMOUNT);

        assertEq(bb.delegates(ALICE), ALICE);
        assertEq(bb.delegates(BOBBY), DELEGATEE);
    }

    function testDelegationRevert() public {
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT / 3);

        assertEq(bb.delegates(ALICE), ALICE);

        vm.expectRevert(abi.encodeWithSelector(IButteredBread.NonDelegatable.selector));
        bb.delegate(DELEGATEE);

        assertEq(bb.delegates(ALICE), ALICE);
    }

    function testDelegationChange() public {
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT / 3);

        assertEq(bb.delegates(ALICE), ALICE);

        IERC20Votes(GNOSIS_BREAD).delegate(DELEGATEE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT / 3);

        assertEq(bb.delegates(ALICE), DELEGATEE);
    }

    function testDelegationDefaultAssignment() public {
        vm.startPrank(ALICE);
        IERC20Votes(GNOSIS_BREAD).delegate(ZERO_ADDR);

        assertEq(bb.delegates(ALICE), ZERO_ADDR);
        assertEq(IERC20Votes(GNOSIS_BREAD).delegates(ALICE), ZERO_ADDR);

        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT);

        assertEq(bb.delegates(ALICE), ALICE);
        assertEq(IERC20Votes(GNOSIS_BREAD).delegates(ALICE), ZERO_ADDR);
    }

    function testDelegationSyncDelegation() public {
        vm.startPrank(ALICE);
        assertEq(bb.delegates(ALICE), ZERO_ADDR);

        IERC20Votes(GNOSIS_BREAD).delegate(DELEGATEE);
        assertEq(bb.delegates(ALICE), ZERO_ADDR);

        bb.syncDelegation();

        assertEq(bb.delegates(ALICE), DELEGATEE);
    }
}

interface Mintable {
    function mint(address account) external payable;
}

contract ButteredBreadTest_Integration is ButteredBreadTest {
    uint256 public start = 32_323_232_323;

    function setUp() public virtual override {
        super.setUp();
        _helperAddLiquidity(ALICE, TOKEN_AMOUNT, TOKEN_AMOUNT);
    }

    function setUpForCycle(YieldDistributorTestWrapper _yieldDistributor) public {
        vm.roll(start - (_cycleLength));
        address yieldDistributorOwner = Ownable2StepUpgradeable(_yieldDistributor).owner();
        vm.prank(yieldDistributorOwner);
        _yieldDistributor.setLastClaimedBlockNumber(vm.getBlockNumber());
        address breadOwner = Ownable2StepUpgradeable(GNOSIS_BREAD).owner();
        vm.prank(breadOwner);
        IBread(GNOSIS_BREAD).setYieldClaimer(address(_yieldDistributor));
        vm.roll(start - (_cycleLength + 1));
        vm.deal(ALICE, _minVotingAmount);
        vm.startPrank(ALICE);
        bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, TOKEN_AMOUNT);
        Mintable(GNOSIS_BREAD).mint{value: _minVotingAmount}(ALICE);
        vm.roll(start);
    }

    function testIntegration() public {
        setUpForCycle(yieldDistributor);
        assertEq(bb.balanceOf(ALICE), TOKEN_AMOUNT * XDAI_FACTOR / fixedPointPercent);
        assertEq(bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), TOKEN_AMOUNT);
        uint256 bbBalance = bb.balanceOf(ALICE);
        uint256 bBalance = IERC20(GNOSIS_BREAD).balanceOf(ALICE);
        assertEq(yieldDistributor.getCurrentVotingPower(ALICE), bbBalance + bBalance);
    }
}

/**
 * @dev Regression coverage for scaling factors that are not a whole multiple of `FIXED_POINT_PERCENT`.
 *  The mint in `_deposit` floors once per deposit while the burn in `_withdraw` floors over the aggregate
 *  balance, so a sum of floors could fall short of the floor of the sum and a full withdrawal reverted in
 *  `_burn` with `ERC20InsufficientBalance`. Existing suites only exercise `XDAI_FACTOR` (700), an exact
 *  multiple of 100, where every division is exact and the shortfall cannot appear.
 */
contract ButteredBreadTest_WithdrawRounding is ButteredBreadTest {
    using stdStorage for StdStorage;

    /// @dev Scaling factor of the live BREAD/WXDAI deployment, which is not a multiple of `FIXED_POINT_PERCENT`
    uint256 public constant LIVE_FACTOR = 32;
    /// @dev Factor agreed in #217: about 2.1X the dollar value of an LP token at a virtual price of ~1.89
    uint256 public constant TARGET_FACTOR = 400;
    /// @dev Factor satisfying the documented `>= FIXED_POINT_PERCENT` invariant that still truncates
    uint256 public constant FRACTIONAL_FACTOR = 132;

    /// @dev Deposits made by 0x37cc13650d0D2A73E181cbF48A1847AE5f0531b5, the account reported in #408
    uint256 public constant LIVE_DEPOSIT_ONE = 2_146_701_100_755_580_030_478;
    uint256 public constant LIVE_DEPOSIT_TWO = 485_633_753_042_731_023_542;

    function setUp() public virtual override {
        super.setUp();
        _helperAddLiquidity(ALICE, 2500 ether, 2500 ether);
    }

    /**
     * @dev Deploy a separate proxy with an arbitrary scaling factor. `initialize` now rejects factors below
     *  `FIXED_POINT_PERCENT`, so the proxy is initialized at 1X and the requested factor is written straight into
     *  storage. That reproduces the live proxy, whose factor of 32 was set before the bound existed.
     */
    function _deployWithFactor(uint256 _factor) internal returns (ButteredBread _bb) {
        address[] memory _liquidityPools = new address[](1);
        _liquidityPools[0] = GNOSIS_CURVE_POOL_XDAI_BREAD;

        uint256[] memory _scalingFactors = new uint256[](1);
        _scalingFactors[0] = fixedPointPercent;

        IButteredBread.InitData memory initData = IButteredBread.InitData({
            breadToken: GNOSIS_BREAD,
            liquidityPools: _liquidityPools,
            scalingFactors: _scalingFactors,
            name: "ButteredBread",
            symbol: "BB"
        });

        _bb = ButteredBread(
            address(
                new TransparentUpgradeableProxy(
                    address(new ButteredBread()),
                    address(this),
                    abi.encodeWithSelector(ButteredBread.initialize.selector, initData)
                )
            )
        );

        stdstore.target(address(_bb)).sig("scalingFactors(address)").with_key(GNOSIS_CURVE_POOL_XDAI_BREAD)
            .checked_write(_factor);
        assertEq(_bb.scalingFactors(GNOSIS_CURVE_POOL_XDAI_BREAD), _factor);

        vm.prank(ALICE);
        curvePoolXdai.approve(address(_bb), type(uint256).max);
    }

    /// @dev Build init data for a single LP with the given factor
    function _initDataWithFactor(uint256 _factor) internal pure returns (IButteredBread.InitData memory) {
        address[] memory _liquidityPools = new address[](1);
        _liquidityPools[0] = GNOSIS_CURVE_POOL_XDAI_BREAD;

        uint256[] memory _scalingFactors = new uint256[](1);
        _scalingFactors[0] = _factor;

        return IButteredBread.InitData({
            breadToken: GNOSIS_BREAD,
            liquidityPools: _liquidityPools,
            scalingFactors: _scalingFactors,
            name: "ButteredBread",
            symbol: "BB"
        });
    }

    /// @dev `initialize` must enforce the same lower bound as `modifyScalingFactor` (#217)
    function testInitializeRevertsBelowBaseFactor(uint256 _factor) public {
        uint256 factor = bound(_factor, 0, fixedPointPercent - 1);
        address implementation = address(new ButteredBread());

        vm.expectRevert(IButteredBread.InvalidValue.selector);
        new TransparentUpgradeableProxy(
            implementation,
            address(this),
            abi.encodeWithSelector(ButteredBread.initialize.selector, _initDataWithFactor(factor))
        );
    }

    /// @dev Factors of 1X and above are still accepted at deployment
    function testInitializeAcceptsBaseFactorAndAbove(uint256 _factor) public {
        uint256 factor = bound(_factor, fixedPointPercent, 10_000);

        ButteredBread _bb = ButteredBread(
            address(
                new TransparentUpgradeableProxy(
                    address(new ButteredBread()),
                    address(this),
                    abi.encodeWithSelector(ButteredBread.initialize.selector, _initDataWithFactor(factor))
                )
            )
        );

        assertEq(_bb.scalingFactors(GNOSIS_CURVE_POOL_XDAI_BREAD), factor);
        assertTrue(_bb.allowlistedLPs(GNOSIS_CURVE_POOL_XDAI_BREAD));
    }

    /**
     * @dev Raising the live factor from 32 to 400 (#217) must give every synced holder 4 ButteredBread per LP token,
     *  and they must still be able to withdraw their whole position afterwards
     */
    function testRaiseLiveFactorToTargetThenFullWithdraw() public {
        ButteredBread _bb = _deployWithFactor(LIVE_FACTOR);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_ONE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_TWO);
        vm.stopPrank();

        uint256 stakedBalance = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(_bb.balanceOf(ALICE), stakedBalance * LIVE_FACTOR / fixedPointPercent);

        address[] memory holders = new address[](1);
        holders[0] = ALICE;
        _bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, TARGET_FACTOR, holders);

        assertEq(_bb.balanceOf(ALICE), stakedBalance * TARGET_FACTOR / fixedPointPercent);

        vm.prank(ALICE);
        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, stakedBalance);

        assertEq(_bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(_bb.balanceOf(ALICE), 0);
        assertEq(curvePoolXdai.balanceOf(address(_bb)), 0);
    }

    /// @dev A holder left out of the sync list keeps the old weight until they next deposit or withdraw
    function testUnsyncedHolderCatchesUpOnNextDeposit() public {
        ButteredBread _bb = _deployWithFactor(LIVE_FACTOR);

        vm.prank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, 100 ether);

        _bb.modifyScalingFactor(GNOSIS_CURVE_POOL_XDAI_BREAD, TARGET_FACTOR, new address[](0));
        assertEq(_bb.balanceOf(ALICE), 100 ether * LIVE_FACTOR / fixedPointPercent);

        vm.prank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, 1 ether);

        assertEq(_bb.balanceOf(ALICE), 101 ether * TARGET_FACTOR / fixedPointPercent);
    }

    /// @dev Two deposits then a full withdrawal, replicating the exact amounts of the reported account
    function testWithdrawFullBalanceAfterTwoDeposits() public {
        ButteredBread _bb = _deployWithFactor(LIVE_FACTOR);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_ONE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_TWO);

        uint256 stakedBalance = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(stakedBalance, LIVE_DEPOSIT_ONE + LIVE_DEPOSIT_TWO);

        /// @dev The frontend unlocks the full reported balance, which is the amount that reverted
        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, stakedBalance);
        vm.stopPrank();

        assertEq(_bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(_bb.balanceOf(ALICE), 0);
        assertEq(curvePoolXdai.balanceOf(address(_bb)), 0);
    }

    /// @dev The same shortfall arises for a factor that respects the documented `>= FIXED_POINT_PERCENT` invariant
    function testWithdrawFullBalanceFractionalFactor() public {
        ButteredBread _bb = _deployWithFactor(FRACTIONAL_FACTOR);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, 1 ether + 1);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, 1 ether + 3);

        uint256 stakedBalance = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, stakedBalance);
        vm.stopPrank();

        assertEq(_bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(_bb.balanceOf(ALICE), 0);
    }

    /// @dev Cumulative minted supply must equal the aggregate entitlement so a full exit always clears
    function testMintedSupplyMatchesAggregateEntitlement() public {
        ButteredBread _bb = _deployWithFactor(LIVE_FACTOR);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_ONE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, LIVE_DEPOSIT_TWO);
        vm.stopPrank();

        uint256 stakedBalance = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(_bb.balanceOf(ALICE), stakedBalance * LIVE_FACTOR / fixedPointPercent);
    }

    /// @dev A withdrawal small enough to floor to zero must not return LP while retaining voting weight
    function testDustWithdrawalDoesNotRetainVotingWeight() public {
        ButteredBread _bb = _deployWithFactor(LIVE_FACTOR);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, 100 ether);

        uint256 balanceBefore = _bb.balanceOf(ALICE);
        /// @dev `3 * 32 / 100` floors to zero under the previous arithmetic
        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, 3);
        vm.stopPrank();

        assertLt(_bb.balanceOf(ALICE), balanceBefore);
        assertEq(
            _bb.balanceOf(ALICE),
            _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD) * LIVE_FACTOR / fixedPointPercent
        );
    }

    /// @dev Any sequence of deposits must leave the whole staked balance withdrawable in one call
    function testFuzzFullWithdrawAfterArbitraryDeposits(uint256 _first, uint256 _second, uint256 _factor) public {
        uint256 factor = bound(_factor, 1, 10_000);
        uint256 available = curvePoolXdai.balanceOf(ALICE) / 2;
        uint256 first = bound(_first, 1, available);
        uint256 second = bound(_second, 1, available);

        ButteredBread _bb = _deployWithFactor(factor);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, first);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, second);

        uint256 stakedBalance = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(stakedBalance, first + second);

        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, stakedBalance);
        vm.stopPrank();

        assertEq(_bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(_bb.balanceOf(ALICE), 0);
    }

    /// @dev Partial withdrawals in arbitrary chunks must never strand LP or desync the scaled balance
    function testFuzzPartialWithdrawalsKeepBalancesInSync(uint256 _deposit, uint256 _chunk, uint256 _factor) public {
        uint256 factor = bound(_factor, 1, 10_000);
        uint256 depositAmount = bound(_deposit, 2, curvePoolXdai.balanceOf(ALICE));
        uint256 chunk = bound(_chunk, 1, depositAmount);

        ButteredBread _bb = _deployWithFactor(factor);

        vm.startPrank(ALICE);
        _bb.deposit(GNOSIS_CURVE_POOL_XDAI_BREAD, depositAmount);
        _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, chunk);

        uint256 remaining = _bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD);
        assertEq(remaining, depositAmount - chunk);
        assertEq(_bb.balanceOf(ALICE), remaining * factor / fixedPointPercent);

        if (remaining > 0) _bb.withdraw(GNOSIS_CURVE_POOL_XDAI_BREAD, remaining);
        vm.stopPrank();

        assertEq(_bb.accountToLPBalance(ALICE, GNOSIS_CURVE_POOL_XDAI_BREAD), 0);
        assertEq(_bb.balanceOf(ALICE), 0);
        assertEq(curvePoolXdai.balanceOf(address(_bb)), 0);
    }
}
