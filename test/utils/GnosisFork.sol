// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.25;

import {Vm} from "forge-std/Vm.sol";

/**
 * @notice Select a fork of Gnosis for a test
 * @dev Forks the block in `GNOSIS_FORK_BLOCK` when it is set, otherwise the latest block. With one block for the
 *  whole run, every test reads the same chain state, so forge fetches each account and storage slot from the RPC
 *  once instead of once per test. CI sets it, because the public RPC it uses rate-limits per minute.
 */
function forkGnosis(Vm _vm) returns (uint256 forkId) {
    string memory url = _vm.rpcUrl("gnosis");
    uint256 blockNumber = _vm.envOr("GNOSIS_FORK_BLOCK", uint256(0));
    forkId = blockNumber == 0 ? _vm.createSelectFork(url) : _vm.createSelectFork(url, blockNumber);
}
