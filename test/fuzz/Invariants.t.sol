// Have our invariant aka properties always hold

// What are our invariants ?

// 1) The total value of DSC should be less than the total value of collateral
// 2) Getter functions shoud never revert <- evergreen invariant

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Test, console} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {DeployDSC} from '../../script/DeployDSC.s.sol';
import {DecentralisedStableCoin} from '../../src/DecentralisedStableCoin.sol';
import {DSCEngine} from '../../src/DSCEngine.sol';
import {HelperConfig} from '../../script/HelperConfig.s.sol';
import {IERC20} from '../../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol';
import {Handler} from './Handler.t.sol';

/**
 * Note In Stateless fuzzing, we test only 1 function at a time with random inputs. 
 * Note In Statefull fuzzing, we test sequences of functions, not just a single function with randome inputs.
 * It is used so that it could catch erros which unit tests can't.
 */

contract Invariants is StdInvariant, Test{// For invariant testing, we need to inherit the StdInvariant
    DeployDSC deployer;
    DecentralisedStableCoin dsc;
    DSCEngine dsce;
    HelperConfig config; 
    address weth;
    address wbtc;
    Handler handler;

    function setUp() external {
        deployer = new DeployDSC();
        (dsc,dsce,config) = deployer.run();
        (,,weth,wbtc,) =  config.activeNetworkConfig();
        // targetContract(address(dsce));
        handler = new Handler(dsce, dsc);
        targetContract(address(handler));

        // hey dont call reedeemCollateral, unless there is collateral to redeem
    }
    
    function invariant_protocolMustHaveMoreValueThantotalSupply() public view {
        // get the vakue of all the collateral in the protocol
        // compare it to all the debit (dsc)
        uint256 totalSupply = dsc.totalSupply();
        uint256 totalWethDeposited = IERC20(weth).balanceOf(address(dsce));
        uint256 totalWBtcDeposited = IERC20(wbtc).balanceOf(address(wbtc));

        uint256 wethValue = dsce.getUsdValue(weth, totalWethDeposited);
        uint256 wbtcValue = dsce.getUsdValue(wbtc, totalWBtcDeposited);

        assert(wethValue+wbtcValue >= totalSupply);
    }

}