// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

contract DSCEngineTest is Test {
    DeployDSC deployer;
    DecentralizedStableCoin dsc;
    DSCEngine dsce;
    HelperConfig config;
    MockV3Aggregator public wethPriceFeed;
    ERC20Mock public wethMock;

    address public USER = makeAddr("user");
    uint256 public constant AMOUNT_COLLATERAL = 10 ether; // 10 ETH
    uint256 public constant STARTING_ERC20_BALANCE = 10 ether;
    uint256 public constant ETH_USD_PRICE = 2000e8;

    function setUp() public {
        wethMock = new ERC20Mock("Wrapped Ether", "WETH", USER, STARTING_ERC20_BALANCE);
        wethPriceFeed = new MockV3Aggregator(8, int256(ETH_USD_PRICE));

        address[] memory tokenAddresses = new address[](1);
        address[] memory priceFeedAddresses = new address[](1);

        tokenAddresses[0] = address(wethMock);
        priceFeedAddresses[0] = address(wethPriceFeed);

        dsc = new DecentralizedStableCoin();
        dsce = new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));

        dsc.transferOwnership(address(dsce));
    }

    ///////////////////////
    // Constructor Tests //
    ///////////////////////
    function testRevertsIfTokenLengthNotEqualPriceFeedLength() public {
        address[] memory tokenAddresses = new address[](1);
        address[] memory priceFeedAddresses = new address[](2);

        tokenAddresses[0] = address(wethMock);
        priceFeedAddresses[0] = address(wethPriceFeed);
        priceFeedAddresses[1] = address(wethPriceFeed);

        vm.expectRevert(DSCEngine.DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength.selector);
        new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));
    }

    //////////////////////
    // Price Tests //
    //////////////////////
    function testGetUsdValue() public {
        uint256 ethAmount = 15e18;
        uint256 expectedUsd = 30000e18;
        uint256 actualUsd = dsce.getUsdValue(address(wethMock), ethAmount);
        assertEq(expectedUsd, actualUsd);
    }

    function testGetTokenAmountFromUsd() public {
        uint256 usdAmount = 100 ether;
        uint256 expectedWeth = 0.05 ether;
        uint256 actualWeth = dsce.getTokenAmountFromUsd(address(wethMock), usdAmount);
        assertEq(expectedWeth, actualWeth);
    }

    //////////////////////
    // Deposit Collateral tests //
    //////////////////////

    function testRevertsIfCollateralZero() public {
        vm.startPrank(USER);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);

        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZero.selector);
        dsce.depositCollateral(address(wethMock), 0);
        vm.stopPrank();
    }

    function testRevertsWithUnapprovedCollateral() public {
        ERC20Mock ranToken = new ERC20Mock("RAN", "RAN", USER, AMOUNT_COLLATERAL);
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCENGINE__NotAllowedToken.selector);
        dsce.depositCollateral(address(ranToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    modifier depositedCollateral() {
        vm.startPrank(USER);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateral(address(wethMock), AMOUNT_COLLATERAL);
        vm.stopPrank();
        _;
    }

    function testCanDepositCollateralAndGetAccountInfo() public depositedCollateral {
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dsce.getAccountInformation(USER);

        uint256 expectedTotalDscMinted = 0;
        uint256 expectedDepositAmount = dsce.getTokenAmountFromUsd(address(wethMock), collateralValueInUsd);
        assertEq(totalDscMinted, expectedTotalDscMinted);
        assertEq(AMOUNT_COLLATERAL, expectedDepositAmount);
    }

    function testCanMintDscAfterDepositingCollateral() public depositedCollateral {
        vm.startPrank(USER);
        uint256 amountToMint = 1000 ether;
        dsce.mintDsc(amountToMint);
        (uint256 dscMinted,) = dsce.getAccountInformation(USER);
        assertEq(dscMinted, amountToMint);
        vm.stopPrank();
    }

    function testRevertsIfHealthFactorBreaksOnMint() public depositedCollateral {
        vm.startPrank(USER);
        uint256 badAmountToMint = 100000 ether;
        // Calculate expected health factor
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dsce.getAccountInformation(USER);
        uint256 collateralAdjustedForThreshold = collateralValueInUsd * 50 / 100;
        uint256 expectedHealthFactor = (collateralAdjustedForThreshold * 1e18) / badAmountToMint;
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__BreaksHealthFactor.selector, expectedHealthFactor));
        dsce.mintDsc(badAmountToMint);
        vm.stopPrank();
    }

    function testCanDepositAndMintInOneTx() public {
        vm.startPrank(USER);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);
        uint256 amountToMint = 1000 ether;
        dsce.depositCollateralAndMintDsc(address(wethMock), AMOUNT_COLLATERAL, amountToMint);

        (uint256 dscMinted, uint256 collateralValueInUsd) = dsce.getAccountInformation(USER);
        assertEq(dscMinted, amountToMint);
        assertGt(collateralValueInUsd, 0);
        vm.stopPrank();
    }

    function testBurnDscAndRedeemCollateral() public {
        vm.startPrank(USER);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDsc(address(wethMock), AMOUNT_COLLATERAL, 1000 ether);
        dsc.approve(address(dsce), 1000 ether);
        dsce.burnDsc(1000 ether);
        // No DSC left, but redeemCollateral does not require DSC approval
        dsce.redeemCollateral(address(wethMock), AMOUNT_COLLATERAL);

        (uint256 minted, uint256 collateralUsd) = dsce.getAccountInformation(USER);
        assertEq(minted, 0);
        assertEq(collateralUsd, 0);
        vm.stopPrank();
    }

    function testRedeemCollateralForDsc() public {
        vm.startPrank(USER);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDsc(address(wethMock), AMOUNT_COLLATERAL, 1000 ether);
        dsc.approve(address(dsce), 1000 ether);
        dsce.redeemCollateralForDsc(address(wethMock), AMOUNT_COLLATERAL, 1000 ether);

        (uint256 minted, uint256 collateralUsd) = dsce.getAccountInformation(USER);
        assertEq(minted, 0);
        assertEq(collateralUsd, 0);
        vm.stopPrank();
    }

    function testLiquidationFlow() public {
        address attacker = makeAddr("attacker");
        address liquidator = makeAddr("liquidator");

        wethMock.mint(attacker, AMOUNT_COLLATERAL);
        wethMock.mint(liquidator, 100 ether);

        vm.startPrank(attacker);
        wethMock.approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDsc(address(wethMock), AMOUNT_COLLATERAL, 1000 ether);
        vm.stopPrank();

        wethPriceFeed.updateAnswer(190e8); // Lower price further to ensure health factor < 1

        vm.startPrank(liquidator);
        // Mint DSC for liquidator via DSCEngine
        wethMock.approve(address(dsce), 100 ether);
        dsce.depositCollateralAndMintDsc(address(wethMock), 100 ether, 1000 ether);
        dsc.approve(address(dsce), 1000 ether);
        vm.expectRevert(DSCEngine.DSCEngine__HealthFactorNotImproved.selector);
        dsce.liquidate(address(wethMock), attacker, 100 ether);

        vm.stopPrank();
    }

    function testHealthFactorIsMaxIfNoMinted() public depositedCollateral {
        uint256 hf = dsce.getHealthFactor();
        assertEq(hf, type(uint256).max);
    }

    function testHealthFactorBreaksAfterOverMint() public depositedCollateral {
        vm.startPrank(USER);
        uint256 badMint = 1e36;
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dsce.getAccountInformation(USER);
        uint256 collateralAdjustedForThreshold = collateralValueInUsd * 50 / 100;
        uint256 expectedHealthFactor = (collateralAdjustedForThreshold * 1e18) / badMint;
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__BreaksHealthFactor.selector, expectedHealthFactor));
        dsce.mintDsc(badMint);
        vm.stopPrank();
    }
}
