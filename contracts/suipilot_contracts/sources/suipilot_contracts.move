module suipilot_contracts::suipilot_contracts;

use std::option::{Self, Option};
use sui::balance::{Self, Balance};
use sui::coin::{Self, Coin};
use sui::event;
use sui::object::{Self, UID};
use sui::sui::SUI;
use sui::transfer;
use sui::tx_context::{Self, TxContext};

const EUnauthorized: u64 = 0;

public struct AgentVault has key, store {
    id: UID,
    owner: address,
    authorized_agent: Option<address>,
    balance: Balance<SUI>,
}

public struct VaultCreated has copy, drop {
    owner: address,
    vault_id: object::ID,
}

public struct AgentAuthorized has copy, drop {
    owner: address,
    vault_id: object::ID,
    agent: address,
}

public struct AgentCleared has copy, drop {
    owner: address,
    vault_id: object::ID,
}

public struct DepositEvent has copy, drop {
    owner: address,
    vault_id: object::ID,
    amount: u64,
    new_balance: u64,
}

public struct WithdrawEvent has copy, drop {
    owner: address,
    vault_id: object::ID,
    amount: u64,
    recipient: address,
    new_balance: u64,
}

public fun create_vault(ctx: &mut TxContext) {
    let owner = ctx.sender();
    let vault = AgentVault {
        id: object::new(ctx),
        owner,
        authorized_agent: option::none(),
        balance: balance::zero(),
    };

    event::emit(VaultCreated {
        owner,
        vault_id: object::id(&vault),
    });

    transfer::public_transfer(vault, owner);
}

public fun set_agent(vault: &mut AgentVault, agent: address, ctx: &TxContext) {
    assert_owner(vault, ctx);
    vault.authorized_agent = option::some(agent);

    event::emit(AgentAuthorized {
        owner: vault.owner,
        vault_id: object::id(vault),
        agent,
    });
}

public fun clear_agent(vault: &mut AgentVault, ctx: &TxContext) {
    assert_owner(vault, ctx);
    vault.authorized_agent = option::none();

    event::emit(AgentCleared {
        owner: vault.owner,
        vault_id: object::id(vault),
    });
}

public fun deposit(vault: &mut AgentVault, coin: Coin<SUI>, ctx: &TxContext) {
    assert_owner(vault, ctx);

    let amount = coin::value(&coin);
    coin::put(&mut vault.balance, coin);

    event::emit(DepositEvent {
        owner: vault.owner,
        vault_id: object::id(vault),
        amount,
        new_balance: balance::value(&vault.balance),
    });
}

public fun withdraw(
    vault: &mut AgentVault,
    amount: u64,
    recipient: address,
    ctx: &mut TxContext,
) {
    assert_owner(vault, ctx);

    let withdrawn = coin::take(&mut vault.balance, amount, ctx);

    event::emit(WithdrawEvent {
        owner: vault.owner,
        vault_id: object::id(vault),
        amount,
        recipient,
        new_balance: balance::value(&vault.balance),
    });

    transfer::public_transfer(withdrawn, recipient);
}

public fun owner(vault: &AgentVault): address {
    vault.owner
}

public fun balance_of(vault: &AgentVault): u64 {
    balance::value(&vault.balance)
}

public fun is_authorized_agent(vault: &AgentVault, candidate: address): bool {
    if (option::is_some(&vault.authorized_agent)) {
        *option::borrow(&vault.authorized_agent) == candidate
    } else {
        false
    }
}

public fun can_control(vault: &AgentVault, candidate: address): bool {
    vault.owner == candidate || is_authorized_agent(vault, candidate)
}

public(package) fun take_sui_for_trading(
    vault: &mut AgentVault,
    amount: u64,
    ctx: &mut TxContext,
): Coin<SUI> {
    coin::take(&mut vault.balance, amount, ctx)
}

public(package) fun deposit_sui_from_trading(vault: &mut AgentVault, coin: Coin<SUI>) {
    coin::put(&mut vault.balance, coin);
}

fun assert_owner(vault: &AgentVault, ctx: &TxContext) {
    assert!(vault.owner == ctx.sender(), EUnauthorized);
}
