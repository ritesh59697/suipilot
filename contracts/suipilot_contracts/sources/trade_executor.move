module suipilot_contracts::trade_executor;

use deepbook::balance_manager::{Self as balance_manager, BalanceManager, DepositCap, TradeCap, WithdrawCap};
use deepbook::constants;
use deepbook::order_info;
use deepbook::pool::{Self as deepbook_pool, Pool};
use std::string::{Self, String};
use sui::clock::Clock;
use sui::coin::Coin;
use sui::event;
use sui::object::{Self, ID, UID};
use sui::sui::SUI;
use sui::transfer;
use sui::tx_context::{Self, TxContext};
use suipilot_contracts::suipilot_contracts::{Self, AgentVault};

const EUnauthorized: u64 = 0;
const EVaultMismatch: u64 = 1;
const EBalanceManagerMismatch: u64 = 2;

public struct TradeExecutor has key, store {
    id: UID,
    owner: address,
    vault_id: ID,
    balance_manager_id: ID,
    trade_cap: TradeCap,
    deposit_cap: DepositCap,
    withdraw_cap: WithdrawCap,
    total_orders: u64,
    last_client_order_id: u64,
    last_deepbook_order_id: u128,
}

public struct TradeExecutorCreated has copy, drop {
    owner: address,
    executor_id: ID,
    vault_id: ID,
    balance_manager_id: ID,
}

public struct BalanceManagerFunded has copy, drop {
    executor_id: ID,
    vault_id: ID,
    balance_manager_id: ID,
    caller: address,
    asset: String,
    amount: u64,
    source: String,
}

public struct DeepBookOrderPlaced has copy, drop {
    executor_id: ID,
    vault_id: ID,
    balance_manager_id: ID,
    pool_id: ID,
    caller: address,
    client_order_id: u64,
    deepbook_order_id: u128,
    is_bid: bool,
    quantity: u64,
    price: u64,
    order_type: u8,
}

public struct DeepBookOrderCancelled has copy, drop {
    executor_id: ID,
    vault_id: ID,
    balance_manager_id: ID,
    pool_id: ID,
    caller: address,
    order_id: u128,
}

public struct SettledAmountsWithdrawn has copy, drop {
    executor_id: ID,
    vault_id: ID,
    balance_manager_id: ID,
    pool_id: ID,
    caller: address,
}

public fun create(vault: &AgentVault, ctx: &mut TxContext) {
    let sender = ctx.sender();
    assert!(suipilot_contracts::owner(vault) == sender, EUnauthorized);

    let mut manager = balance_manager::new_with_custom_owner(sender, ctx);
    let trade_cap = balance_manager::mint_trade_cap(&mut manager, ctx);
    let deposit_cap = balance_manager::mint_deposit_cap(&mut manager, ctx);
    let withdraw_cap = balance_manager::mint_withdraw_cap(&mut manager, ctx);
    let balance_manager_id = balance_manager::id(&manager);
    transfer::public_share_object(manager);

    let executor = TradeExecutor {
        id: object::new(ctx),
        owner: sender,
        vault_id: object::id(vault),
        balance_manager_id,
        trade_cap,
        deposit_cap,
        withdraw_cap,
        total_orders: 0,
        last_client_order_id: 0,
        last_deepbook_order_id: 0,
    };

    event::emit(TradeExecutorCreated {
        owner: sender,
        executor_id: object::id(&executor),
        vault_id: object::id(vault),
        balance_manager_id,
    });

    transfer::public_transfer(executor, sender);
}

public fun fund_balance_manager_with_vault_sui(
    executor: &TradeExecutor,
    vault: &mut AgentVault,
    balance_manager: &mut BalanceManager,
    amount: u64,
    ctx: &mut TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let coin = suipilot_contracts::take_sui_for_trading(vault, amount, ctx);
    balance_manager::deposit_with_cap(balance_manager, &executor.deposit_cap, coin, ctx);

    event::emit(BalanceManagerFunded {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        caller: ctx.sender(),
        asset: string::utf8(b"SUI"),
        amount,
        source: string::utf8(b"vault"),
    });
}

public fun fund_balance_manager_with_coin<T>(
    executor: &TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    coin: Coin<T>,
    asset_label: vector<u8>,
    ctx: &TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let amount = coin.value();
    balance_manager::deposit_with_cap(balance_manager, &executor.deposit_cap, coin, ctx);

    event::emit(BalanceManagerFunded {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        caller: ctx.sender(),
        asset: string::utf8(asset_label),
        amount,
        source: string::utf8(b"wallet"),
    });
}

public fun withdraw_sui_from_balance_manager_to_vault(
    executor: &TradeExecutor,
    vault: &mut AgentVault,
    balance_manager: &mut BalanceManager,
    amount: u64,
    ctx: &mut TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let coin: Coin<SUI> = balance_manager::withdraw_with_cap(
        balance_manager,
        &executor.withdraw_cap,
        amount,
        ctx,
    );
    suipilot_contracts::deposit_sui_from_trading(vault, coin);
}

public fun withdraw_asset_to_recipient<T>(
    executor: &TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    amount: u64,
    recipient: address,
    ctx: &mut TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let coin: Coin<T> = balance_manager::withdraw_with_cap(
        balance_manager,
        &executor.withdraw_cap,
        amount,
        ctx,
    );
    transfer::public_transfer(coin, recipient);
}

public fun place_limit_order<BaseAsset, QuoteAsset>(
    executor: &mut TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    pool: &mut Pool<BaseAsset, QuoteAsset>,
    order_type: u8,
    self_matching_option: u8,
    price: u64,
    quantity: u64,
    is_bid: bool,
    expire_timestamp: u64,
    clock: &Clock,
    ctx: &TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let client_order_id = next_client_order_id(executor);
    let trade_proof = balance_manager::generate_proof_as_trader(
        balance_manager,
        &executor.trade_cap,
        ctx,
    );
    let order_info = deepbook_pool::place_limit_order(
        pool,
        balance_manager,
        &trade_proof,
        client_order_id,
        order_type,
        self_matching_option,
        price,
        quantity,
        is_bid,
        constants::fee_is_deep(),
        expire_timestamp,
        clock,
        ctx,
    );
    let deepbook_order_id = order_info::order_id(&order_info);

    executor.total_orders = executor.total_orders + 1;
    executor.last_deepbook_order_id = deepbook_order_id;

    event::emit(DeepBookOrderPlaced {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        pool_id: order_info::pool_id(&order_info),
        caller: ctx.sender(),
        client_order_id,
        deepbook_order_id,
        is_bid,
        quantity,
        price,
        order_type,
    });
}

public fun place_market_order<BaseAsset, QuoteAsset>(
    executor: &mut TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    pool: &mut Pool<BaseAsset, QuoteAsset>,
    self_matching_option: u8,
    quantity: u64,
    is_bid: bool,
    clock: &Clock,
    ctx: &TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let client_order_id = next_client_order_id(executor);
    let trade_proof = balance_manager::generate_proof_as_trader(
        balance_manager,
        &executor.trade_cap,
        ctx,
    );
    let order_info = deepbook_pool::place_market_order(
        pool,
        balance_manager,
        &trade_proof,
        client_order_id,
        self_matching_option,
        quantity,
        is_bid,
        constants::fee_is_deep(),
        clock,
        ctx,
    );
    let deepbook_order_id = order_info::order_id(&order_info);

    executor.total_orders = executor.total_orders + 1;
    executor.last_deepbook_order_id = deepbook_order_id;

    event::emit(DeepBookOrderPlaced {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        pool_id: order_info::pool_id(&order_info),
        caller: ctx.sender(),
        client_order_id,
        deepbook_order_id,
        is_bid,
        quantity,
        price: order_info::price(&order_info),
        order_type: order_info::order_type(&order_info),
    });
}

public fun cancel_order<BaseAsset, QuoteAsset>(
    executor: &TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    pool: &mut Pool<BaseAsset, QuoteAsset>,
    order_id: u128,
    clock: &Clock,
    ctx: &TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let trade_proof = balance_manager::generate_proof_as_trader(
        balance_manager,
        &executor.trade_cap,
        ctx,
    );
    deepbook_pool::cancel_order(pool, balance_manager, &trade_proof, order_id, clock, ctx);

    event::emit(DeepBookOrderCancelled {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        pool_id: object::id(pool),
        caller: ctx.sender(),
        order_id,
    });
}

public fun withdraw_settled_amounts<BaseAsset, QuoteAsset>(
    executor: &TradeExecutor,
    vault: &AgentVault,
    balance_manager: &mut BalanceManager,
    pool: &mut Pool<BaseAsset, QuoteAsset>,
    ctx: &TxContext,
) {
    assert_can_trade(executor, vault, ctx.sender());
    assert_balance_manager(executor, balance_manager);

    let trade_proof = balance_manager::generate_proof_as_trader(
        balance_manager,
        &executor.trade_cap,
        ctx,
    );
    deepbook_pool::withdraw_settled_amounts(pool, balance_manager, &trade_proof);

    event::emit(SettledAmountsWithdrawn {
        executor_id: object::id(executor),
        vault_id: object::id(vault),
        balance_manager_id: executor.balance_manager_id,
        pool_id: object::id(pool),
        caller: ctx.sender(),
    });
}

public fun owner(executor: &TradeExecutor): address {
    executor.owner
}

public fun bound_vault_id(executor: &TradeExecutor): ID {
    executor.vault_id
}

public fun balance_manager_id(executor: &TradeExecutor): ID {
    executor.balance_manager_id
}

public fun total_orders(executor: &TradeExecutor): u64 {
    executor.total_orders
}

public fun last_client_order_id(executor: &TradeExecutor): u64 {
    executor.last_client_order_id
}

public fun last_deepbook_order_id(executor: &TradeExecutor): u128 {
    executor.last_deepbook_order_id
}

public fun no_restriction(): u8 {
    constants::no_restriction()
}

public fun immediate_or_cancel(): u8 {
    constants::immediate_or_cancel()
}

public fun fill_or_kill(): u8 {
    constants::fill_or_kill()
}

public fun post_only(): u8 {
    constants::post_only()
}

public fun self_matching_allowed(): u8 {
    constants::self_matching_allowed()
}

public fun cancel_taker(): u8 {
    constants::cancel_taker()
}

public fun cancel_maker(): u8 {
    constants::cancel_maker()
}

fun next_client_order_id(executor: &mut TradeExecutor): u64 {
    let next_id = executor.last_client_order_id + 1;
    executor.last_client_order_id = next_id;
    next_id
}

fun assert_balance_manager(executor: &TradeExecutor, balance_manager: &BalanceManager) {
    assert!(executor.balance_manager_id == balance_manager::id(balance_manager), EBalanceManagerMismatch);
}

fun assert_can_trade(executor: &TradeExecutor, vault: &AgentVault, caller: address) {
    assert!(executor.vault_id == object::id(vault), EVaultMismatch);
    assert!(suipilot_contracts::can_control(vault, caller), EUnauthorized);
}
