// Decentralised Stable coin Engine

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {DecentralisedStableCoin} from "./DecentralisedStableCoin.sol";
import {ReentrancyGuard} from "../lib/openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "../lib/chainlink-brownie-contracts/contracts/src/v0.4/interfaces/AggregatorV3Interface.sol";
import {console} from "../lib/forge-std/src/console.sol";

// /Users/chiranshu/Desktop/WebDevelopment/web3/Foundry/foundry-defi-stablecoin-f23/

/**
 * @title DSCEngine
 * @author Darshit Khandelwal
 *
 * This system is designed to be as minimal as possuble, and have the token maintained a t token == $t peg.
 *
 * This stablecoin has following properties:
 *  A) Exogenous Collateral
 *  B) Dollar Oegged
 *  C) Algorithmically Stable
 *
 * It is smaller to DAI , if DAI had no governance , no fees and was only backed by WETH and WBTC
 * Our DSC system should alwayss be: "overcollateralized". At no point, should the value of all collateral <= the $ backed
 *       value of all the DSC
 *
 * @notice This contract is the core of the Decentralized Stablecoin system. It handles all the logic
 *       for minting and redeeming DSC, as well as depositing and withdrawing collateral.
 * @notice This contract is based on the MakerDAO DSS system
 */

contract DSCEngine is ReentrancyGuard {
    /* 
    Basically, we mint x dollars worth of stablecoins (like DSC), and to ensure we don’t abuse the system, we must 
    deposit more than x dollars worth of crypto (this is called overcollateralization).If the value of our collateral 
    falls below a safe ratio (e.g., 150%)(undercollateralization), a smart contract automatically liquidates(sell) our 
    collateral to maintain the system’s health and the peg.A peg means keeping the value of a currency stable by 
    linking it to another — like the US Dollar.Example: We mint $50 worth of DSC by locking $100 worth of ETH. If the 
    ETH value drops to $40,below the liquidation threshold, the system liquidates it.

    If the collateral (e.g., ETH) backing the DSC falls below the required collateralization ratio, the position becomes eligible for liquidation.

    A liquidator can step in to burn DSC (often their own DSC or DSC they acquire on the market) to reduce the circulating supply.
    In return, the liquidator receives a portion of the collateral (e.g., ETH) from the under-collateralized position, often at a discount as an incentive.

    The DSC that the liquidator uses is removed from circulation (burned). This ensures that the overall system remains solvent and the remaining DSC in circulation is still backed by sufficient collateral.

    After liquidation, the remaining collateral (if any) is left for the original user to claim.

    Why Burning DSC Is Necessary:
    Burning DSC during liquidation ensures that the protocol doesn't become over-leveraged (more DSC circulating than is properly backed by collateral). The system maintains its peg by reducing excess DSC supply, aligning it with the remaining collateral.

    Example:
    You minted 50 DSC backed by $100 ETH (150% collateralization).
    ETH's price drops, and your collateral is worth only $60. Now, your position is under-collateralized.
    A liquidator burns 50 DSC to reduce the system's risk and claims some of your ETH as a reward.
    Any leftover ETH after liquidation remains yours to claim.



    REAL LIFE EXAMPLE -> 
    Imagine you have ₹1,50,000 worth of gold.
    You go to a pawn shop and give your gold.
    They give you ₹50,000 in cash, but they keep your gold as collateral.
    You can use the ₹50,000 however you want — spend it, invest it, etc.
    Later, you come back, return ₹50,000, and get your gold back.
    In DeFi:
    A) Gold = ETH
    B) Pawn shop = Smart Contract
    C) Cash = DSC
    D) Loan = Minting
    E) Paying back loan = Burning DSC
    */

    ///////////////
    //   ERRORS  //
    ///////////////
    error DSCEngine__NeedsMoreThanZero();
    error DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength();
    error DSCEngine__NotAllowedToken();
    error DSCEngine__TransferFailed();
    error DSCEngine__BreaksHealthFactor(uint256 userHealthFactor);
    error DSCEngine__MintFailed();
    error DSCEngine__HealthFactorOk();
    error DSCEngine__HealthFactorNotImproved();

    /////////////////////
    // STATE VARIABLES //
    /////////////////////

    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18;
    uint256 private constant LIQUIDATION_THRESHOLD = 50;
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;
    uint256 private constant LIQUIDATION_BONUS = 10; // means 10% bonus will be given to the liquidator

    mapping(address token => address priceFeed) private s_pricefeeds; // we will be creating a mapping for tokens to price feeds.
    // It stores like, these are the allowed tokens with the following price feed.
    // We are using pricefeeds, bcoz we would like to know the current value of ETH, so that we can know if
    // the user is undercollaterelised or not.
    mapping(address user => mapping(address token => uint256 amount))
        private s_collateralDeposited;
    mapping(address user => uint256 amountDscMinted) private s_DSCMinted;
    // Mapping of each user balances with the token addresses and their respective amount raised as collateral.
    address[] private s_collateralTokens; // vector consisting of all types of tokens
    DecentralisedStableCoin private immutable i_dsc;

    /////////////////////
    //     EVENTS      //
    /////////////////////

    event CollateralDeposited(
        address indexed user,
        address indexed token,
        uint256 indexed amount
    );
    event CollateralRedeemed(
        address indexed redeemedFrom,
        address indexed redeemedTo,
        address indexed token,
        uint256 amount
    );

    ///////////////
    // MODIFIERS //
    ///////////////

    modifier moreThanZero(uint256 amount) {
        if (amount == 0) {
            revert DSCEngine__NeedsMoreThanZero();
        }
        _;
    }

    modifier isAllowedToken(address token) {
        if (s_pricefeeds[token] == address(0)) {
            revert DSCEngine__NotAllowedToken();
        }
        _;
    }

    ///////////////
    // FUNCTIONS //
    ///////////////

    constructor(
        address[] memory tokenAddresses,
        address[] memory priceFeedAddress,
        address dscAddress
    ) {
        // All the conversions(Price feeds) will be for USD(Ex. ETH/USD , BTC/USD , MKR/USD, etc)
        if (tokenAddresses.length != priceFeedAddress.length) {
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength();
        }

        for (uint256 i = 0; i < tokenAddresses.length; i++) {
            s_pricefeeds[tokenAddresses[i]] = priceFeedAddress[i];
            s_collateralTokens.push(tokenAddresses[i]);
        }
        i_dsc = DecentralisedStableCoin(dscAddress);
        // “Treat the contract deployed at dscAddress as a DecentralisedStableCoin contract, so I can call its functions like .mint() or .burn() from here.”
        // We aew nir
    }

    ////////////////////////
    // EXTERNAL FUNCTIONS //
    ////////////////////////

    /*
     * @param tokenCollateralAddress: The ERC20 token address of the collateral you're depositing
     * @param amountCollateral: The amount of collateral you're depositing
     * @param amountDscToMint: The amount of DSC you want to mint
     * @notice This function will deposit your collateral and mint DSC in one transaction
     */

    function depositCollateralAndMintDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDSCToMint
    ) external {
        depositCollateral(tokenCollateralAddress, amountCollateral);
        mintDsc(amountDSCToMint);
    }

    /*
     * notice follows CEI
     * @param tokenCollateralAddress: The contract address of the type of token you want to deposit as collateral.
     * @param amountCollateral: The amount we will be putting as collateral
     */

    function depositCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral
    )
        public
        moreThanZero(amountCollateral)
        isAllowedToken(tokenCollateralAddress)
        nonReentrant
    {
        // What a Reentrancy Attack is: A malicious contract can call withdraw() again from within the fallback() function before balances[msg.sender] = 0 executes — draining all funds.
        // Using nonReentrant prevents this dangerous vulnerabilities in smart contracts.
        s_collateralDeposited[msg.sender][
            tokenCollateralAddress
        ] += amountCollateral;
        // When we change the states, we mus emit events
        emit CollateralDeposited(
            msg.sender,
            tokenCollateralAddress,
            amountCollateral
        );
        bool success = IERC20(tokenCollateralAddress).transferFrom(
            msg.sender,
            address(this),
            amountCollateral
        ); // explanation of line could be understood by seing the terms itself
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /**
     *
     * @param tokenCollateralAddress: The collateral address to redeem
     * @param amountCollateral: The amount of collateral to redeem
     * @param amountDscToBurn : The amount of DSC to burn
     * This function burns DSC and redeeem underlying collateral in one transaction
     */

    function redeemCollateralForDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDscToBurn
    ) external moreThanZero(amountCollateral) nonReentrant {
        burnDsc(amountDscToBurn); // First burn some DSC, so that health factor remains in check
        redeemCollateral(tokenCollateralAddress, amountCollateral);
        // Dont need to check health factor, its already checked in redeemCollateral function
    }

    // CEI -< Check Effects interactions
    function redeemCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral
    ) public {
        _redeemCollateral(
            tokenCollateralAddress,
            amountCollateral,
            msg.sender,
            msg.sender
        );
        revertIfHealthFactorIsBroken(msg.sender);
    }

    /*
     * @notice follows CEI (what the hell is thiss..)
     * @param amountDscToMint The amount of decentralised to mint
     * @notice They must have more collateral than the minimum thereshold
     *
     */
    // Here, we would need to check if the collateral value > DSA amount
    function mintDsc(
        uint256 amountDscToMint
    ) public moreThanZero(amountDscToMint) nonReentrant {
        s_DSCMinted[msg.sender] += amountDscToMint;
        // The minting is done by the smart contract, not user.
        // The user calls the mintDsc function, but the contract interacts with the DSC token contract to create (mint) new DSC tokens and assigns them to the user.
        // What if the theu minted too much DSC (say $150 DSC is minted, and collateral was only $100ETH)
        revertIfHealthFactorIsBroken(msg.sender);

        bool minted = i_dsc.mint(msg.sender, amountDscToMint);
        if (!minted) {
            revert DSCEngine__MintFailed();
        }
        revertIfHealthFactorIsBroken(msg.sender);
    }

    /* Here in above function , say we have $100 ETh, and $20 DSC, if we first redeem collateral, then our health factor would go down
    so, first we burn DSC, then redeem our collateral
    */

    function burnDsc(uint256 amount) public moreThanZero(amount) {
        _burnDsc(amount, msg.sender, msg.sender);
        revertIfHealthFactorIsBroken(msg.sender); //Will never be used
    }

    // If we do start nearing undercollateralisation, we need someone to liquidate positions.
    // $100 ETH backing $50 DSC
    // $20 ETH back $50 DSC <-- DSC isn't worth it !!
    /* Suppose $75 backing $50 DSC, it is way lower than our 200% threshold($100 ETH must had been backing $50DSC)
    So, Liquidator takes $75 backing and burns off the $50 DSC    

    SUMMARY: In short: If someone’s collateral falls below the required level, a liquidator can pay off their debt (burn DSC) and claim their collateral, helping keep the system safe and solvent.
    Real Life Ex) -> 
    I deposit a ₹100 crore car as collateral and mint ₹50 crore worth of DSC (a stablecoin loan).
    Later, the value of my car drops to ₹10 crore, which makes my loan undercollateralized.
    A liquidator steps in, burns ₹50 crore worth of DSC (usually from their own balance), and in return, claims ownership of my ₹10 crore car.
    This process removes my debt from the system and transfers the undercollateralized collateral to the liquidator, helping maintain the stability and solvency of the protocol.
    */
    // So now, if someone is almost undercollateralized, we need to liquidate their position. We will pay you to liquidate them

    /**
     * @param collateral : The erc20 collateral address to liquidate(The amount Liquidator will get as reward after he finishes the debt of the person)
     * @param user : The user who has broken the health Factor
     * @param debtToCover : The amount of DSC you want to burn to improve the user's health factor.
     * notice: You can partially liquidate the user, as long as health factor in under control
     * You will get a liquidation bonus for taking the user's funds
     * notice: This function working assumes the protocol will be roughly 200% overcollateralized in order for this to work. (Ex $20 backs $50 DSc, so no one
     * is gonna pay back your debt !!))
     * notice: A know bug would be if the protocol were 200% or less collateralised . then we would not be able to inccetive the liquidators.
     * For ex) If the price of the cllateral plummeted before anyone could be liquidated
     * USE CEI
     */

    /*
        ✅ Basic Flow in a Collateralized Stablecoin System (like DSC)
        User deposits collateral
        → e.g., ₹100 crore worth of ETH, BTC, or another accepted asset.

        Protocol verifies the value
        → Ensures it's valid and overcollateralized (e.g., at least 150%).

        User mints DSC (stablecoins) against that collateral
        → e.g., the user mints ₹50 crore worth of DSC.

        💡 Minting = borrowing: The user is essentially taking a loan in DSC, backed by their collateral.
     */
    function liquidate(
        address collateral,
        address user,
        uint256 debtToCover
    ) external moreThanZero(debtToCover) nonReentrant {
        // Check health factor of user
        uint256 startingUserHealthFactor = _healthFactor(user);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            revert DSCEngine__HealthFactorOk();
        }
        // Now we want to burn the DSC 'debt'
        // ex) $140 ETh, $100 DSC => Debt to cover => $100
        // $100 of DSC == ??? ETH

        // When a liquidator burns (covers) some DSC debt, the protocol needs to calculate how much collateral (in tokens) that debt is worth.
        // This is what is stored in below variable
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUSd(
            collateral,
            debtToCover
        );
        // Now give the liquidator 10% bonus
        // We should implement a feature to liquidate in the event the protocol is insolvent
        // and sweeps extra amount into the treasury.
        uint256 bonusCollateral = (tokenAmountFromDebtCovered *
            LIQUIDATION_BONUS) / LIQUIDATION_PRECISION;

        uint256 totalCollateralToRedeem = tokenAmountFromDebtCovered +
            bonusCollateral;
        _redeemCollateral(
            collateral,
            totalCollateralToRedeem,
            user,
            msg.sender
        );

        // Now We need to Burn The DSC
        _burnDsc(debtToCover, user, msg.sender); // paying to msg.sender
        uint256 endingUserHealthFactor = _healthFactor(user);
        if (endingUserHealthFactor <= startingUserHealthFactor) {
            revert DSCEngine__HealthFactorNotImproved();
        }
        // Now the liquidator has , suppose, cleared the debt of his friend , 'user' , Now check if the Liquidator's health factor is good or not
        revertIfHealthFactorIsBroken(msg.sender);
    }

    function getHealthFactor() external {
        // Tells how healthy the users are
    }

    /////////////////////////////////////////
    // Private and Internal view functions //
    /////////////////////////////////////////

    /**
     *
     * @param amounDscToBurn : Amount of DSC to burn
     * @param onBehalfOf : address of person's debt we are paying
     * @param dscFrom: the one who called the function(msg.sender)
     * @notice Low level internal function , do not call unless the function calling it is checking for health factor being broken
     */
    function _burnDsc(
        uint256 amounDscToBurn,
        address onBehalfOf,
        address dscFrom
    ) private {
        // if ppl fear they have very much DSC and less collateral, they can burn their DSC
        s_DSCMinted[onBehalfOf] -= amounDscToBurn;
        bool success = i_dsc.transferFrom(
            dscFrom,
            address(this),
            amounDscToBurn
        );

        if (!success) {
            revert DSCEngine__TransferFailed();
        }
        i_dsc.burn(amounDscToBurn);
        // here, no need to check the health factor, since removing the DSC will not be going to reduce heallth factor.
    }

    // We can redeem collateral from anybody, it can be any 3rd party.
    function _redeemCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        address from,
        address to
    ) private {
        // from-> whose money is to be liquidated , to -> liquidator
        // Getting the colatterlised money out now
        // 1) Health factor must be over 1, after collateral is pulled

        // If this below value is going -ve, it would automatically , thats how solidity works !
        s_collateralDeposited[from][tokenCollateralAddress] -= amountCollateral; /// msg.sender is the one redeeming the collateral
        emit CollateralRedeemed(
            from,
            to,
            tokenCollateralAddress,
            amountCollateral
        );

        bool success = IERC20(tokenCollateralAddress).transfer(
            msg.sender,
            amountCollateral
        ); // It transfers the specified amount of collateral tokens from the DSCEngine contract back to the user who is redeeming their collateral. This is how the user gets their tokens back when they withdraw or redeem collateral.
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    function _getAccountInformation(
        address user
    )
        private
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        totalDscMinted = s_DSCMinted[user];
        collateralValueInUsd = getAccountCollateralValue(user);
    }

    /*
     * Retruns how close to liquidation a user is
     * If a user goes below 1, then they can get liquidated
     *
     */
    function _healthFactor(address user) private view returns (uint256) {
        // We need total DSC Minted and total collateral VALUE
        (
            uint256 totalDscMinted,
            uint256 collateralValueInUsd
        ) = _getAccountInformation(user);

        uint256 collateralAdjustedForThreshold = (collateralValueInUsd *
            LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        // The above statement means, the collateral must be altease twice the value of DSC

        // Ex) $1000 ERH / 100 DSA
        // 1000 * 50 = 50000 / 100 = 500 / 100 > 1 -> Correct !
        return (collateralAdjustedForThreshold * PRECISION) / totalDscMinted;
    }

    function revertIfHealthFactorIsBroken(address user) internal view {
        // 1) Check health factor(If they have enough collateral)
        // 2) Else revert
        uint256 userHealthFactor = _healthFactor(user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine__BreaksHealthFactor(userHealthFactor);
        }
    }

    /////////////////////////////////////////
    // Public and External view functions //
    /////////////////////////////////////////

    function getTokenAmountFromUSd(
        address token,
        uint256 usdAMountInWei
    ) public view returns (uint256) {
        // price of ETH (token)
        // We have $/ETH , then how much ETH is that ??
        // $2000 / ETH , $1000  => ?? ETH (We need to divide $ value with $/ETH)

        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_pricefeeds[token]); // This line is just a priceFeed,and will be used to tell 1 Token = x USD , x = ?
        // console.log(priceFeed);
        (, int256 price, , , ) = priceFeed.latestRoundData(); // This is the 'x' (from above line)
        // ($10e18 * 1e18) / ($2000e8 * 1e10)
        return
            (usdAMountInWei * PRECISION) /
            ((uint256(price)) * ADDITIONAL_FEED_PRECISION);
    }

    function getAccountCollateralValue(
        address user
    ) public view returns (uint256) {
        // Loop through each collateral token, get the amount they have deposited , and add
        // it to the total prize , to get the USD value
        uint256 tokenCollateralValue = 0;
        for (uint256 i = 0; i < s_collateralTokens.length; i++) {
            // We will traverse through all the possuble types of tokens
            address token = s_collateralTokens[i]; // Particular type of token
            uint256 amount = s_collateralDeposited[user][token]; // amount deposited for that particular
            tokenCollateralValue += getUsdValue(token, amount);
        }
        return tokenCollateralValue;
    }

    function getUsdValue(
        address token,
        uint256 amount
    ) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(
            s_pricefeeds[token]
        );
        (, int256 price, , , ) = priceFeed.latestRoundData();
        // 1 BTC = x Rs (price)
        // amount BTX = ? Rs
        // res -> amount * price
        return
            (uint256(price) * ADDITIONAL_FEED_PRECISION * amount) / PRECISION;
    }

    // Since _getAccountInformation is a private function, we had to make a public function so that we could access it !
    function getAccountInformation(
        address user
    )
        external
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        (totalDscMinted, collateralValueInUsd) = _getAccountInformation(user);
    }


    function getCollateralTokens() external view returns (address[] memory) {
        return s_collateralTokens;
    }

    function getCollateralBalanceOfUser(address user, address token) external view returns (uint256) {
        return s_collateralDeposited[user][token];
    }
}
