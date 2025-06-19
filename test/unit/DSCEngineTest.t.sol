// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from '../../lib/forge-std/src/Test.sol';
import {DeployDSC} from '../../script/DeployDSC.s.sol';
import {DecentralisedStableCoin} from '../../src/DecentralisedStableCoin.sol';
import {DSCEngine} from '../../src/DSCEngine.sol';
import {HelperConfig} from '../../script/HelperConfig.s.sol';
// import {ERC20Mock} from '../../lib/openzeppelin-contracts/contracts/mocks/token/ERC20Mock.sol';
import { ERC20Mock } from "../mocks/ERC20Mock.sol";

contract DSCEngineTest is Test {

    DeployDSC deployer;
    DecentralisedStableCoin dsc;
    DSCEngine dsce;
    HelperConfig config;
    address ethUsdPriceFeed;
    address weth;
    address btcUsdPriceFeed;
    address public USER = makeAddr("user");
    uint256 public constant AMOUNT_COLLATERAL =  10 ether;
    uint256 public constant STARTING_ERC20_BALANCE = 10 ether;

    
    function setUp() public {
        deployer = new DeployDSC();
        (dsc, dsce, config) = deployer.run();
        (ethUsdPriceFeed, btcUsdPriceFeed,weth,,) = config.activeNetworkConfig();// returns a struct of type NetworkConfig that contains all the configuration values for your current network.
        ERC20Mock(weth).mint(USER,STARTING_ERC20_BALANCE); // It means, Treat the contract at address weth as an ERC20Mock contract, so I can call its functions (like mint) on it.
    }

    ///////////////
    // Price Test//
    ///////////////

    function testGetUsdValue() public view {
        uint256 ethAmount = 15e18;
        // 15e18 * 2000 / ETH => 30,000e18
        uint256 expectedUsd = 30000e18;
        uint256 actualUsd = dsce.getUsdValue(weth,ethAmount);
        assertEq(actualUsd, expectedUsd);
    }

    function testGetTokenAmountFromUsd() public view { // This test is just the opposite of above test
        uint256 usdAmount = 100 ether;

        uint256 expectedWeth = 0.05 ether;
        uint256 actualWeth = dsce.getTokenAmountFromUSd(weth,usdAmount);
        assertEq(expectedWeth, actualWeth);
    }


    //////////////////////////////
    // Deposit Collateral Tests //
    //////////////////////////////

    function testRevertIfCollateralZero() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);// means DSCE contract can spend upto AMOUNT_COLLATERAL WETH on behalf of user(transfer funds from the users account to dsce's address)
        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZero.selector);
        dsce.depositCollateral(weth,0);

        vm.stopPrank();
    }

    function testRevertsWithUnapprovecCollateral() public {
        ERC20Mock randdomToken = new ERC20Mock("RAN", "RAN", USER, 100e18); // We will check for any randome token, which has not been stored in our mapping.

        vm.startPrank(USER); 
        vm.expectRevert(DSCEngine.DSCEngine__NotAllowedToken.selector);
        dsce.depositCollateral(address(randdomToken),AMOUNT_COLLATERAL); // This line must revert, since randomeToken is not stored in mapping.
        vm.stopPrank();
    }

    /////////////////////
    // Constructor Test//
    /////////////////////
    address[] public tokenAddresses;
    address[] public priceFeedAddressses;
    function testRevertIfTokenLengthDoesNotMatchPriceFeedsLength() public {
        tokenAddresses.push(weth);
        priceFeedAddressses.push(ethUsdPriceFeed);
        priceFeedAddressses.push(btcUsdPriceFeed);

        vm.expectRevert(DSCEngine.DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength.selector);
        new DSCEngine(tokenAddresses, priceFeedAddressses, address(dsc));// This must revert, since 1 != 2
    }

    modifier depositedCollateral() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
        _;
    }
    function testCanDepositCollateralAndGetAccountInformation() public depositedCollateral {
        (uint256 totalDScMinted, uint256 collateralValueInUsd) = dsce.getAccountInformation(USER);
        uint256 expectedMintedDsc = 0;// bcoz the user has just deposited the collateral, for minting dsc, he also need to call the function of mintDsc..
        uint256 expectedDepositAmount = dsce.getTokenAmountFromUSd(weth, collateralValueInUsd);// value in usd
        assertEq(totalDScMinted,expectedMintedDsc );
        assertEq(AMOUNT_COLLATERAL, expectedDepositAmount);
    }
}