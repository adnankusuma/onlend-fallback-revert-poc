// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Test} from "forge-std/Test.sol";

import {NodeOracle} from "src/oracle/NodeOracle.sol";
import {NodeManager} from "src/oracle/node-manager/NodeManager.sol";
import {NodeDefinition} from "src/oracle/node-manager/lib/NodeDefinition.sol";
import {IOracle} from "src/oracle/interfaces/IOracle.sol";
import {IPool} from "src/pool/interfaces/IPool.sol";

import {MockAggregatorV3} from "../mocks/MockAggregatorV3.sol";
import {MockPool} from "../unit/pool/mocks/MockPool.sol";

/// @notice Pass-2 PoC for finding C2: NodeManager._processParents processes every parent
///         eagerly and lets any parent revert bubble up, so the fallback parent of a
///         STALENESS_CIRCUIT_BREAKER (and PRICE_DEVIATION_CIRCUIT_BREAKER) is only reached
///         when the primary processes successfully but is stale or deviating. When the
///         primary feed fails harder — a negative Chainlink answer, which
///         AggregatorV3Node's SafeCast turns into a revert, or a reverting aggregator —
///         getPrice reverts and the configured fallback is never consulted. Borrows,
///         collateral withdrawals and liquidations on every pool priced by the node
///         revert until the primary feed recovers.
contract C2FallbackRevertPoC is Test {
    address internal admin = makeAddr("admin");
    address internal updater = makeAddr("updater");

    MockAggregatorV3 internal primaryFeed;
    MockAggregatorV3 internal fallbackFeed;
    NodeOracle internal nodeOracle;
    IPool internal pool;

    function setUp() public {
        vm.warp(1_800_000_000);
        primaryFeed = new MockAggregatorV3(8, 2000e8, block.timestamp);
        fallbackFeed = new MockAggregatorV3(8, 2000e8, block.timestamp);

        NodeManager nodeManager = NodeManager(Clones.clone(address(new NodeManager())));
        nodeManager.initialize(new NodeDefinition.Data[](0));

        bytes32 primaryId = nodeManager.registerNode(
            NodeDefinition.NodeType.AGGREGATOR_V3, abi.encode(address(primaryFeed)), new bytes32[](0)
        );
        bytes32 fallbackId = nodeManager.registerNode(
            NodeDefinition.NodeType.AGGREGATOR_V3, abi.encode(address(fallbackFeed)), new bytes32[](0)
        );

        bytes32[] memory parents = new bytes32[](2);
        parents[0] = primaryId;
        parents[1] = fallbackId;
        bytes32 breakerNodeId = nodeManager.registerNode(
            NodeDefinition.NodeType.STALENESS_CIRCUIT_BREAKER, abi.encode(uint256(1 hours)), parents
        );

        pool = new MockPool();
        nodeOracle = NodeOracle(Clones.clone(address(new NodeOracle())));
        NodeOracle.PoolNodeConfig[] memory configs = new NodeOracle.PoolNodeConfig[](1);
        configs[0] = NodeOracle.PoolNodeConfig({pool: address(pool), nodeId: breakerNodeId, assetDecimals: 18});
        nodeOracle.initialize(admin, updater, address(nodeManager), configs);
    }

    function test_C2_FallbackServesWhenPrimaryMerelyStale() public {
        // Control: primary goes stale with a valid answer; the fallback takes over.
        primaryFeed.setAnswer(1900e8, block.timestamp - 2 hours);
        fallbackFeed.setAnswer(2000e8, block.timestamp);

        IOracle.PriceFeed memory pf = nodeOracle.getPrice(pool);
        assertEq(pf.price, 2000e18, "fallback price must be served for a stale primary");
    }

    function test_C2_NegativePrimaryAnswerDefeatsFallback() public {
        // The primary feed prints a negative answer (a known Chainlink failure mode for
        // rate-like feeds). AggregatorV3Node reverts in SafeCast.toUint256, the revert
        // bubbles through _processParents, and the fresh fallback is never reached.
        primaryFeed.setAnswer(-5e8, block.timestamp);
        fallbackFeed.setAnswer(2000e8, block.timestamp);

        vm.expectRevert();
        nodeOracle.getPrice(pool);
    }

    function test_C2_RevertingPrimaryFeedDefeatsFallback() public {
        // Same outcome when the aggregator itself reverts (paused aggregator, proxy
        // incident): the fallback parent is configured and healthy but unreachable.
        primaryFeed.setShouldRevertOnLatestRoundData(true);
        fallbackFeed.setAnswer(2000e8, block.timestamp);

        vm.expectRevert();
        nodeOracle.getPrice(pool);
    }
}
