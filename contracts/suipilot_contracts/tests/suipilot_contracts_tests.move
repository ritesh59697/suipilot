#[test_only]
module suipilot_contracts::suipilot_contracts_tests;

use sui::coin::{Self, Coin};
use sui::object;
use sui::sui::SUI;
use sui::test_scenario;
use sui::transfer;
use suipilot_contracts::suipilot_contracts::{Self, AgentVault};
use suipilot_contracts::trade_executor::{Self, TradeExecutor};

#[test]
fun test_create_authorize_deposit_and_withdraw() {
    let owner = @0xA11CE;
    let agent = @0xB0B;
    let mut scenario = test_scenario::begin(owner);

    {
        suipilot_contracts::create_vault(scenario.ctx());
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let mut vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        assert!(suipilot_contracts::owner(&vault) == owner);
        assert!(suipilot_contracts::balance_of(&vault) == 0);

        suipilot_contracts::set_agent(&mut vault, agent, scenario.ctx());
        assert!(suipilot_contracts::is_authorized_agent(&vault, agent));

        let deposit_coin = coin::mint_for_testing<SUI>(1_000, scenario.ctx());
        suipilot_contracts::deposit(&mut vault, deposit_coin, scenario.ctx());
        assert!(suipilot_contracts::balance_of(&vault) == 1_000);

        suipilot_contracts::withdraw(&mut vault, 400, owner, scenario.ctx());
        assert!(suipilot_contracts::balance_of(&vault) == 600);

        test_scenario::return_to_sender(&scenario, vault);
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        assert!(suipilot_contracts::balance_of(&vault) == 600);
        test_scenario::return_to_sender(&scenario, vault);

        let withdrawn_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
        assert!(coin::value(&withdrawn_coin) == 400);
        let _ = coin::burn_for_testing(withdrawn_coin);
    };

    scenario.end();
}

#[test, expected_failure]
fun test_non_owner_cannot_withdraw() {
    let owner = @0xA11CE;
    let attacker = @0xBAD;
    let mut scenario = test_scenario::begin(owner);

    {
        suipilot_contracts::create_vault(scenario.ctx());
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let mut vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        let deposit_coin = coin::mint_for_testing<SUI>(250, scenario.ctx());
        suipilot_contracts::deposit(&mut vault, deposit_coin, scenario.ctx());
        transfer::public_transfer(vault, attacker);
    };

    test_scenario::next_tx(&mut scenario, attacker);
    {
        let mut vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        suipilot_contracts::withdraw(&mut vault, 100, attacker, scenario.ctx());
        test_scenario::return_to_sender(&scenario, vault);
    };

    scenario.end();
}

#[test]
fun test_trade_executor_creation() {
    let owner = @0xA11CE;
    let agent = @0xB0B;
    let mut scenario = test_scenario::begin(owner);

    {
        suipilot_contracts::create_vault(scenario.ctx());
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let mut vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        suipilot_contracts::set_agent(&mut vault, agent, scenario.ctx());
        trade_executor::create(&vault, scenario.ctx());
        test_scenario::return_to_sender(&scenario, vault);
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        let executor = test_scenario::take_from_sender<TradeExecutor>(&scenario);

        assert!(trade_executor::owner(&executor) == owner);
        assert!(trade_executor::bound_vault_id(&executor) == object::id(&vault));
        assert!(trade_executor::balance_manager_id(&executor) != object::id(&vault));
        assert!(trade_executor::total_orders(&executor) == 0);

        test_scenario::return_to_sender(&scenario, vault);
        test_scenario::return_to_sender(&scenario, executor);
    };

    scenario.end();
}

#[test, expected_failure]
fun test_trade_executor_create_rejects_non_owner() {
    let owner = @0xA11CE;
    let attacker = @0xBAD;
    let mut scenario = test_scenario::begin(owner);

    {
        suipilot_contracts::create_vault(scenario.ctx());
    };

    test_scenario::next_tx(&mut scenario, owner);
    {
        let vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        transfer::public_transfer(vault, attacker);
    };

    test_scenario::next_tx(&mut scenario, attacker);
    {
        let vault = test_scenario::take_from_sender<AgentVault>(&scenario);
        trade_executor::create(&vault, scenario.ctx());
        test_scenario::return_to_sender(&scenario, vault);
    };

    scenario.end();
}
