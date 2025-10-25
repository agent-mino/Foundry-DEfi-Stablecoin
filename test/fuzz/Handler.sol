// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Test} from "forge-std/Test.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/ERC20Mock.sol";

contract Handler is Test {
    DSCEngine dsce;
    DecentralizedStableCoin dsc;

    ERC20Mock weth;
    ERC20Mock wbtc;

    uint256 MAX_DEPOSIT_SIZE = type(uint96).max; // the max uint96 value
    uint256 public ghost_depositCollateralCount;
    uint256 public ghost_redeemCollateralCount;
    uint256 public ghost_mintDscCount;
    uint256 public ghost_burnDscCount;
    uint256 public ghost_depositCollateralAndMintDscCount;
    uint256 public ghost_redeemCollateralForDscCount;

    constructor(DSCEngine _dscEngine, DecentralizedStableCoin _dsc) {
        dsce = _dscEngine;
        dsc = _dsc;

        address[] memory collateralTokens = dsce.getCollateralTokens();
        weth = ERC20Mock(collateralTokens[0]);
        wbtc = ERC20Mock(collateralTokens[1]);

        // Initialize some basic state to avoid edge cases
        _initializeBasicState();
    }

    function _initializeBasicState() internal {
        // Give some initial collateral to the handler
        vm.startPrank(address(this));
        weth.mint(address(this), 1000e18);
        wbtc.mint(address(this), 1000e18);
        weth.approve(address(dsce), 1000e18);
        wbtc.approve(address(dsce), 1000e18);
        dsce.depositCollateral(address(weth), 100e18);
        dsce.depositCollateral(address(wbtc), 10e18);
        vm.stopPrank();
    }

    function depositCollateral(uint256 collateralSeed, uint256 amountCollateral) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        amountCollateral = bound(amountCollateral, 1, MAX_DEPOSIT_SIZE);

        vm.startPrank(address(this));
        collateral.mint(address(this), amountCollateral);
        collateral.approve(address(dsce), amountCollateral);
        dsce.depositCollateral(address(collateral), amountCollateral);
        vm.stopPrank();

        ghost_depositCollateralCount++;
    }

    function redeemCollateral(uint256 collateralSeed, uint256 amountCollateral) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);

        // Always check collateral for the Handler contract address
        uint256 maxCollateral = dsce.getCOllateralBalanceOfUser(address(this), address(collateral));

        // If no collateral available, return early
        if (maxCollateral == 0) {
            return;
        }

        // Bound the amount to what's actually available
        amountCollateral = bound(amountCollateral, 1, maxCollateral);

        // Use try-catch to handle any reverts gracefully
        try dsce.redeemCollateral(address(collateral), amountCollateral) {
            ghost_redeemCollateralCount++;
        } catch {
            // If it reverts, that's fine - the invariant should still hold
        }
    }

    function mintDsc(uint256 amountDscToMint) public {
        amountDscToMint = bound(amountDscToMint, 1, MAX_DEPOSIT_SIZE);

        // Check if user has enough collateral to mint this amount
        uint256 totalCollateralValue = dsce.getAccountCollateralValue(address(this));
        uint256 minCollateralNeeded = (amountDscToMint * dsce.getLiquidatorThreshold()) / 100;

        if (totalCollateralValue < minCollateralNeeded) {
            return;
        }

        try dsce.mintDsc(amountDscToMint) {
            ghost_mintDscCount++;
        } catch {
            // If it reverts, that's fine - the invariant should still hold
        }
    }

    function burnDsc(uint256 amountDscToBurn) public {
        uint256 maxDscToBurn = dsc.balanceOf(address(this));
        if (maxDscToBurn == 0) {
            return;
        }
        amountDscToBurn = bound(amountDscToBurn, 1, maxDscToBurn);

        try dsce.burnDsc(amountDscToBurn) {
            ghost_burnDscCount++;
        } catch {
            // If it reverts, that's fine - the invariant should still hold
        }
    }

    function depositCollateralAndMintDsc(uint256 collateralSeed, uint256 amountCollateral, uint256 amountDscToMint)
        public
    {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        amountCollateral = bound(amountCollateral, 1, MAX_DEPOSIT_SIZE);
        amountDscToMint = bound(amountDscToMint, 1, MAX_DEPOSIT_SIZE);

        vm.startPrank(address(this));
        collateral.mint(address(this), amountCollateral);
        collateral.approve(address(dsce), amountCollateral);
        dsce.depositCollateralAndMintDsc(address(collateral), amountCollateral, amountDscToMint);
        vm.stopPrank();

        ghost_depositCollateralAndMintDscCount++;
    }

    function redeemCollateralForDsc(uint256 collateralSeed, uint256 amountCollateral, uint256 amountDscToBurn) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        uint256 maxCollateral = dsce.getCOllateralBalanceOfUser(address(this), address(collateral));
        uint256 maxDscToBurn = dsc.balanceOf(address(this));

        if (maxCollateral == 0 || maxDscToBurn == 0) {
            return;
        }

        amountCollateral = bound(amountCollateral, 1, maxCollateral);
        amountDscToBurn = bound(amountDscToBurn, 1, maxDscToBurn);

        try dsce.redeemCollateralForDsc(address(collateral), amountCollateral, amountDscToBurn) {
            ghost_redeemCollateralForDscCount++;
        } catch {
            // If it reverts, that's fine - the invariant should still hold
        }
    }

    function _getCollateralFromSeed(uint256 collateralSeed) private view returns (ERC20Mock) {
        if (collateralSeed % 2 == 0) {
            return weth;
        }
        return wbtc;
    }
}
