// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MiniAMM} from "../src/MiniAMM.sol";
import {TestToken} from "./TestToken.sol";

/// @notice Local playground: deploys two test tokens and a MiniAMM pool on anvil and seeds it with liquidity.
/// Usage:
///   anvil                                   # terminal 1
///   forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast   # terminal 2
contract DeployLocal is Script {
    // anvil's default account #0 — a publicly known DEV key, worthless outside a local node
    uint256 internal constant ANVIL_KEY_0 = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function run() external returns (TestToken tokenA, TestToken tokenB, MiniAMM amm) {
        uint256 key = vm.envOr("PRIVATE_KEY", ANVIL_KEY_0);
        address deployer = vm.addr(key);

        vm.startBroadcast(key);
        tokenA = new TestToken("Test Token A", "TKA");
        tokenB = new TestToken("Test Token B", "TKB");
        amm = new MiniAMM(IERC20(address(tokenA)), IERC20(address(tokenB)));

        tokenA.mint(deployer, 10_000_000 ether);
        tokenB.mint(deployer, 10_000_000 ether);
        tokenA.approve(address(amm), type(uint256).max);
        tokenB.approve(address(amm), type(uint256).max);

        // initial price: 1 TKA = 4 TKB (same numbers as the task example, scaled by 1e18)
        amm.addLiquidity(1_000_000 ether, 4_000_000 ether, 0);
        vm.stopBroadcast();

        console.log("Deployer      ", deployer);
        console.log("TokenA (TKA)  ", address(tokenA));
        console.log("TokenB (TKB)  ", address(tokenB));
        console.log("MiniAMM       ", address(amm));
        console.log("reserveA (TKA)", amm.reserveA() / 1 ether);
        console.log("reserveB (TKB)", amm.reserveB() / 1 ether);
        console.log("LP supply     ", amm.totalSupply());
    }
}
