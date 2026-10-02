// Layout of Contract:
// version
// imports
// interfaces, libraries, contracts
// errors
// Type declarations
// State variables
// Events
// Modifiers
// Functions

// Layout of Functions:
// constructor
// receive function (if exists)
// fallback function (if exists)
// external
// public
// internal
// private
// view & pure functions

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/interfaces/AggregatorV3Interface.sol";
import {OracleLib} from "./libraries/OracleLib.sol";

/**
 * @title DSCEngine
 * @author SANUSI ALAMIN
 *
 * THE SYSTEM IS DESIGNED TO BE AS MINIMAL AS POSSIBLE, AND HAVE THE TOKENS MAINTAIN A 1 TOKEN == $1 PEG.
 *
 * THIS STABLECOIN HAS THE PROPERTIES:
 * -EXOGENOUS COLLATERAL
 * -DOLLAR PEGGED
 * -ALGORITHMICALLY STABLE
 *
 * IT IS SIMILAR TO DAI IF DAI HAD NO GOVERNANCE, NO FEES AND WAS ONLY BACKED BY WETH AND WBTC.
 *
 * OUR DSC SYSTEM SHOULD ALWAYS BE "OVERCOLLATERIZED". AT NO POINT SHOULD THE VALUE OF ALL COLLATERAL <= THE $ BACKED VALUE OF THE DSC
 *
 * @notice THIS CONTRACT IS THE CORE OF THE DSC SYSTEM. IT HANDLES ALL THE LOGIC FOR MINING AND REDEEMING DSC, AS WELL AS DEPOSITING & WITHDRAWING COLLATERAL.
 *
 * @notice THIS CONTRACT IS VERY LOOSELY BASEF ON THE MAKERDAO DSS (DAI) SYSTEM.
 */
contract DSCEngine is ReentrancyGuard {
    ////////////////////
    // Errors //
    ////////////////////
    error DSCEngine__NeedsMoreThanZero();
    error DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength();
    error DSCENGINE__NotAllowedToken();
    error DSCEngine__TransferFailed();
    error DSCEngine__BreaksHealthFactor(uint256 healthFactor);
    error DSCEngine__MintFailed();
    error DSCEngine__HealthFactorOk();
    error DSCEngine__HealthFactorNotImproved();
    error DSCEngine__InsufficientDscToBurn();
    error DSCEngine__InsufficientCollateral();

    ////////////////////
    // TYPE //
    ////////////////////
    using OracleLib for AggregatorV3Interface;

    ////////////////////
    // State Variables //
    ////////////////////
    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10; // 10^10
    uint256 private constant PRECISION = 1e18; // 10^18
    uint256 private constant LIQUIDATION_THRESHOLD = 50; // 200% OVERCOLLATERALIZATION = 2 * PRECISION
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18; // 1
    uint256 private constant LIQUIDATOR_BONUS = 10; //  // 10% LIQUIDATOR BONUS

    mapping(address token => address priceFeed) private s_priceFeeds;
    mapping(address user => mapping(address token => uint256 amount)) private s_collateralDeposited;
    mapping(address user => uint256 amountDscMinted) private s_DSCMinted;
    address[] private s_collateralTokens;

    DecentralizedStableCoin private immutable i_dsc;

    ////////////////////
    // Events //
    ////////////////////
    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amountCollateral);
    event CollateralRedeemed(
        address indexed redeemedFrom, address indexed redeemedTo, address indexed token, uint256 amount
    );
    ////////////////////
    // Modifiers //
    ////////////////////

    modifier moreThanZero(uint256 amount) {
        if (amount == 0) {
            revert DSCEngine__NeedsMoreThanZero();
        }
        _;
    }

    modifier isAllowedToken(address token) {
        if (s_priceFeeds[token] == address(0)) {
            revert DSCENGINE__NotAllowedToken();
        }
        _;
    }
    ////////////////////
    // Functions //
    ////////////////////

    constructor(address[] memory tokenAddresses, address[] memory priceFeedAddresses, address dscAddress) {
        //USD PRICE FEED
        if (tokenAddresses.length != priceFeedAddresses.length) {
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength();
        }
        for (uint256 i = 0; i < tokenAddresses.length; i++) {
            s_priceFeeds[tokenAddresses[i]] = priceFeedAddresses[i];
            s_collateralTokens.push(tokenAddresses[i]);
        }
        i_dsc = DecentralizedStableCoin(dscAddress);
    }

    //  External Functions //
    ////////////////////////

    /**
     *
     * @param tokenCollateralAddress THE ADDRESS OF THE TOKEN TO DEPOSIT AS COLLATERAL
     * @param amountCollateral THE AMOUNT OF COLLATERAL TO DEPOSIT
     * @param amountDscToMint THE AMOUNT OF DECENTRALIZED STABLECOIN TO MINT
     * @notice THIS FUNCTION WILL DEPOSIT YOUR COLLATERAL AND MINT DSC IN ONE TRANSACTION
     */
    function depositCollateralAndMintDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDscToMint
    ) external {
        depositCollateral(tokenCollateralAddress, amountCollateral);
        mintDsc(amountDscToMint);
    }
    /**
     * @notice FOLLOWS CEI
     * @param tokenCollateralAddress THE ADDRESS OF THE TOKEN TO DEPOSIT AS COLLATERAL
     * @param amountCollateral THE AMOUNT OF COLLATERAL TO DEPOSIT
     */

    function depositCollateral(address tokenCollateralAddress, uint256 amountCollateral)
        public
        moreThanZero(amountCollateral)
        isAllowedToken(tokenCollateralAddress)
        nonReentrant
    {
        s_collateralDeposited[msg.sender][tokenCollateralAddress] += amountCollateral;
        emit CollateralDeposited(msg.sender, tokenCollateralAddress, amountCollateral);
        bool success = IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /**
     *
     * @param tokenCollateralAddress THE COLLATERAL ADDRESS TO REDEEM
     * @param amountCollateral THE AMOUNT OF COLLATERAL TO REDEEM
     * @param amountDscToBurn THE AMOUNT OF DSC TO BURN
     * @notice THIS FUNCTION BURNS DSC AND REDEEMS UNDERLYING COLLATERAL IN ONE TRANSACTION
     */
    function redeemCollateralForDsc(address tokenCollateralAddress, uint256 amountCollateral, uint256 amountDscToBurn)
        external
    {
        burnDsc(amountDscToBurn);
        redeemCollateral(tokenCollateralAddress, amountCollateral);
        // "redeemCollateral" CHECKS HEALTH FACTOR
    }

    // HEALTH FACTOR MUST BE OVER 1 AFTER COLLATERAL PULLED
    function redeemCollateral(address tokenCollateralAddress, uint256 amountCollateral)
        public
        moreThanZero(amountCollateral)
        nonReentrant
    {
        _redeemCollateral(msg.sender, msg.sender, tokenCollateralAddress, amountCollateral);
        _revertHealthFactorIsBroken(msg.sender);
    }

    /**
     *
     * @param amountDscToMint THE AMOUNT OF DECENTRALIZED STABLECOIN TO MINT
     * @notice FOLLOWS CEI
     * @notice THEY MUST HAVE MORE COLLATERAL VALUE THAN MINIMUM THRESHOLD
     */
    function mintDsc(uint256 amountDscToMint) public moreThanZero(amountDscToMint) nonReentrant {
        s_DSCMinted[msg.sender] += amountDscToMint;
        _revertHealthFactorIsBroken(msg.sender);
        bool minted = i_dsc.mint(msg.sender, amountDscToMint);
        if (!minted) {
            revert DSCEngine__MintFailed();
        }
    }

    function burnDsc(uint256 amount) public moreThanZero(amount) {
        _burnDsc(amount, msg.sender, msg.sender);
        _revertHealthFactorIsBroken(msg.sender); // I don't this would hit...
    }

    // IF SOMEONE IS ALMOST UNDERCOLLATERALIZED, WE WILL PAY YOU TO LIQUIDATE THEM!

    /**
     *
     * @param collateral THE ERC20 COLLATERAL ADDRESS TO LIQUIDATE FROM THE USER
     * @param user THE USER WHO HAS BROKEN THE HEALTH FACTOR. THEIR _HEALTHFACTOR SHOULD BE BELOW MIN_HEA;TH_FACTOR
     * @param debtToCover THE MOUNT OF DSC YOU WANT TO BURN TO IMPROVE THE USERS HEALT FACTOR
     * @notice YOU CAN PARTIALLY LIQUIDATE USERS
     * @notice YOU WILL GET A LIQUIDATION BONUS FOR TAKING THE USERS FUNDS
     * @notice THIS FUNCTION WORKING ASSUMES THAT THE PROTOCOL IS 200%  OVERCOLLATERALIZED
     * @notice A KNOWN BUG WOULD BE IF THE PROTOCOL WERE 100% OR LESS COLLATERALIZED, THEN WE WOULDN'T WE ABLE TO INCENTIVIZE THE LIQUIDATORS
     */
    function liquidate(address collateral, address user, uint256 debtToCover)
        external
        moreThanZero(debtToCover)
        nonReentrant
    {
        uint256 startingUserHealthFactor = _healthFactor(user);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            revert DSCEngine__HealthFactorOk();
        }
        // BURN USER DSC "DEBT"
        // TAKE COLLATERAL
        // BAD USER: $140 ETH, $100 DSC
        // DEBT TO COVER = $100
        // $100 DSC = ? ETH?
        // 0.05 ETH
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUsd(collateral, debtToCover);
        // GIVE LIQUIDATOR 10% INCENTIVE
        // LIQUIDATOR GETS $110 WETH FOR 100 DSC
        // IMPLEMENT FEATURE TO LIQUIDATE IF PROTOCOL IS INSOLVENT
        // AND SWEEP EXTRA AMOUNTS INTO A TREASURY

        // 0.05 * 0.1 = 0.005 GETTING 0.055
        uint256 bonusCollateral = (tokenAmountFromDebtCovered * LIQUIDATOR_BONUS) / LIQUIDATION_PRECISION;
        uint256 totalCollateralToRedeem = tokenAmountFromDebtCovered + bonusCollateral;
        _redeemCollateral(user, msg.sender, collateral, totalCollateralToRedeem);
        // BURN DSC
        _burnDsc(debtToCover, user, msg.sender);

        uint256 endingUserHealthFactor = _healthFactor(user);
        if (endingUserHealthFactor >= startingUserHealthFactor) {
            revert DSCEngine__HealthFactorNotImproved();
        }
        _revertHealthFactorIsBroken(msg.sender);
    }

    function getHealthFactor() external view returns (uint256) {
        return _healthFactor(msg.sender);
    }

    ////////////////////
    // Private & Internal View Functions //
    ////////////////////

    /*
     * @dev LOW-LEVEL INTERNAL FUNCTION, DO NOT CALL UNLESS THE FUNCTION CALLING IT IS CHECKING FOR HEALTH FACTORS BEING BROKEN
    */
    function _burnDsc(uint256 amountDscToBurn, address onBehalfOf, address dscFrom) private {
        uint256 currentMinted = s_DSCMinted[onBehalfOf];
        if (amountDscToBurn > currentMinted) {
            revert DSCEngine__InsufficientDscToBurn();
        }
        s_DSCMinted[onBehalfOf] = currentMinted - amountDscToBurn;
        bool success = i_dsc.transferFrom(dscFrom, address(this), amountDscToBurn);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
        i_dsc.burn(amountDscToBurn);
    }

    function _redeemCollateral(address from, address to, address tokenCollateralAddress, uint256 amountCollateral)
        private
    {
        uint256 currentCollateral = s_collateralDeposited[from][tokenCollateralAddress];
        if (amountCollateral > currentCollateral) {
            revert DSCEngine__InsufficientCollateral();
        }
        s_collateralDeposited[from][tokenCollateralAddress] = currentCollateral - amountCollateral;
        emit CollateralRedeemed(from, to, tokenCollateralAddress, amountCollateral);

        bool success = IERC20(tokenCollateralAddress).transfer(to, amountCollateral);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    function _getAccountInformation(address user)
        private
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        totalDscMinted = s_DSCMinted[user];
        collateralValueInUsd = getAccountCollateralValue(user);
    }
    /**
     * RETURNS HOW CLOSE TO LIQUIDATION A USER IS
     * IF A USER IS BELOW 1, THEY CAN GET LIQUIDATED
     *
     */

    function _healthFactor(address user) private view returns (uint256) {
        (uint256 totalDscMinted, uint256 CollateralValueInUsd) = _getAccountInformation(user);
        if (totalDscMinted == 0) {
            return type(uint256).max;
        }
        uint256 collateralAdjustedForThreshold = CollateralValueInUsd * LIQUIDATION_THRESHOLD / LIQUIDATION_PRECISION;
        return (collateralAdjustedForThreshold * PRECISION) / totalDscMinted;
    }
    // 1. CHECK HEALTH FACTOR (DO THEY HAVE ENOUGH COLLATERAL?)
    // 2. IF NOT, REVERT

    function _revertHealthFactorIsBroken(address user) internal view {
        uint256 userHealthFactor = _healthFactor(user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine__BreaksHealthFactor(userHealthFactor);
        }
    }

    ////////////////////
    // public & External View Functions //
    ////////////////////

    function getTokenAmountFromUsd(address token, uint256 usdAmountInWei) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (, int256 price,,,) = priceFeed.staleCheckLatestRoundData();
        return ((usdAmountInWei * PRECISION) / (uint256(price) * ADDITIONAL_FEED_PRECISION));
    }

    function getAccountCollateralValue(address user) public view returns (uint256 totalCollateralValueInUsd) {
        for (uint256 i = 0; i < s_collateralTokens.length; i++) {
            address token = s_collateralTokens[i];
            uint256 amount = s_collateralDeposited[user][token];
            totalCollateralValueInUsd += getUsdValue(token, amount);
        }
        return totalCollateralValueInUsd;
    }

    function getUsdValue(address token, uint256 amount) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (, int256 price,,,) = priceFeed.staleCheckLatestRoundData();

        return ((uint256(price) * ADDITIONAL_FEED_PRECISION) * amount) / PRECISION; //(1000 * 1e8 * (1e10)) * 1000 * 1e18;
    }

    function getAccountInformation(address user)
        external
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        (totalDscMinted, collateralValueInUsd) = _getAccountInformation(user);
    }

    function getLiquidationBonus() external pure returns (uint256) {
        return LIQUIDATOR_BONUS;
    }

    function getCollateralTokenPriceFeed(address token) external view returns (address) {
        return s_priceFeeds[token];
    }

    function getCollateralTokens() external view returns (address[] memory) {
        return s_collateralTokens;
    }

    function getMinHealthFactor() external pure returns (uint256) {
        return MIN_HEALTH_FACTOR;
    }

    function getLiquidatorThreshold() external pure returns (uint256) {
        return LIQUIDATION_THRESHOLD;
    }

    function getCOllateralBalanceOfUser(address user, address token) external view returns (uint256) {
        return s_collateralDeposited[user][token];
    }

    function getPrecision() external pure returns (uint256) {
        return PRECISION;
    }

    function getDsc() external view returns (address) {
        return address(i_dsc);
    }
}
