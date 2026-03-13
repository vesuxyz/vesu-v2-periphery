use alexandria_math::i257::i257;
use starknet::ContractAddress;
use vesu_v2_periphery::swap::Swap;

#[derive(Serde, Drop, Clone)]
pub enum ModifyLeverAction {
    IncreaseLever: IncreaseLeverParams,
    DecreaseLever: DecreaseLeverParams,
}

#[derive(Serde, Drop, Clone)]
pub struct ModifyLeverParams {
    pub action: ModifyLeverAction,
}

#[derive(Serde, Drop, Clone)]
pub struct ModifyLeverResponse {
    pub collateral_delta: i257,
    pub debt_delta: i257,
    pub margin_delta: i257,
}

#[derive(Serde, Drop, Clone)]
pub struct IncreaseLeverParams {
    pub pool: ContractAddress,
    pub collateral_asset: ContractAddress,
    pub user: ContractAddress,
    pub add_margin: u128,
    pub add_margin_is_wrapped: bool,
    pub lever_amount: u128,
    pub margin_swap: Array<Swap>,
    pub margin_swap_limit_amount: u128,
}

#[derive(Serde, Drop, Clone)]
pub struct DecreaseLeverParams {
    pub pool: ContractAddress,
    pub collateral_asset: ContractAddress,
    pub debt_asset: ContractAddress,
    pub user: ContractAddress,
    pub sub_margin: u128,
    pub recipient: ContractAddress,
    pub lever_swap: Array<Swap>,
    pub lever_swap_limit_amount: u128,
    pub lever_swap_weights: Array<u128>,
    pub withdraw_swap: Array<Swap>,
    pub withdraw_swap_limit_amount: u128,
    pub withdraw_swap_weights: Array<u128>,
    pub close_position: bool,
}

#[starknet::interface]
pub trait I4626<TContractState> {
    fn asset(ref self: TContractState) -> ContractAddress;
    fn deposit(ref self: TContractState, assets: u256, recipient: ContractAddress) -> u256;
    fn redeem(ref self: TContractState, shares: u256, receiver: ContractAddress, owner: ContractAddress) -> u256;
}

#[starknet::interface]
pub trait IMultiply4626<TContractState> {
    fn modify_lever(
        ref self: TContractState, modify_lever_params: ModifyLeverParams
    ) -> ModifyLeverResponse;
}

#[starknet::contract]
pub mod Multiply4626 {
    use alexandria_math::i257::I257Trait;
    use ekubo::components::shared_locker::{call_core_with_callback, consume_callback_data, handle_delta};
    use ekubo::interfaces::core::{ICoreDispatcher, ILocker};
    use ekubo::interfaces::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
    use ekubo::types::i129::i129;
    use starknet::storage::{StoragePointerReadAccess, StoragePointerWriteAccess};
    use starknet::{ContractAddress, get_caller_address, get_contract_address};
    use vesu::data_model::{Amount, AmountDenomination, ModifyPositionParams, Position, UpdatePositionResponse};
    use vesu::pool::{IPoolDispatcher, IPoolDispatcherTrait};
    use vesu_v2_periphery::multiply4626::{
        DecreaseLeverParams, IMultiply4626, ModifyLeverAction, IncreaseLeverParams,
        ModifyLeverParams, ModifyLeverResponse, I4626Dispatcher, I4626DispatcherTrait,
    };
    use vesu_v2_periphery::swap::{TokenAmount, apply_weights, assert_empty_token_amounts, swap};

    #[storage]
    struct Storage {
        core: ICoreDispatcher,
    }

    #[derive(Drop, starknet::Event)]
    struct IncreaseLever {
        #[key]
        pool: ContractAddress,
        #[key]
        collateral_asset: ContractAddress,
        #[key]
        debt_asset: ContractAddress,
        #[key]
        user: ContractAddress,
        margin: u256,
        collateral_delta: u256,
        debt_delta: u256,
    }

    #[derive(Drop, starknet::Event)]
    struct DecreaseLever {
        #[key]
        pool: ContractAddress,
        #[key]
        collateral_asset: ContractAddress,
        #[key]
        debt_asset: ContractAddress,
        #[key]
        user: ContractAddress,
        collateral_delta: u256,
        debt_delta: u256,
        margin_amount: u256,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        IncreaseLever: IncreaseLever,
        DecreaseLever: DecreaseLever,
    }

    #[constructor]
    fn constructor(ref self: ContractState, core: ICoreDispatcher) {
        self.core.write(core);
    }

    #[generate_trait]
    impl InternalFunctions of InternalFunctionsTrait {
        fn increase_lever(
            ref self: ContractState, increase_lever_params: IncreaseLeverParams
        ) -> ModifyLeverResponse {
            let core = self.core.read();

            let IncreaseLeverParams {
                pool,
                collateral_asset,
                user,
                add_margin,
                add_margin_is_wrapped,
                margin_swap,
                margin_swap_limit_amount,
                lever_amount,
            } = increase_lever_params;

            let pool_dispatcher = IPoolDispatcher { contract_address: pool };
            let debt_asset = I4626Dispatcher { contract_address: collateral_asset }.asset();

            // - swap margin asset to debt asset (1.)
            let margin_amount = if margin_swap.len() != 0 {
                let (margin_amount_, debt_amount_) = swap(
                    core, margin_swap.clone(), margin_swap_limit_amount
                );
                assert!(
                    add_margin == 0
                        && debt_amount_.token == debt_asset
                        && add_margin_is_wrapped == false,
                    "invalid-margin-swap-assets"
                );

                // - transfer margin to multiplier
                assert!(
                    IERC20Dispatcher { contract_address: margin_amount_.token }
                        .transferFrom(
                            user, get_contract_address(), margin_amount_.amount.mag.into()
                        ),
                    "transfer-from-failed"
                );

                // - handleDelta for both (1.)
                handle_delta(
                    core,
                    margin_amount_.token,
                    i129 { mag: margin_amount_.amount.mag, sign: false },
                    get_contract_address()
                );
                handle_delta(
                    core,
                    debt_amount_.token,
                    i129 { mag: debt_amount_.amount.mag, sign: true },
                    get_contract_address()
                );

                debt_amount_.amount.mag
            } else {
                // - transfer margin to multiplier
                assert!(
                    IERC20Dispatcher {
                        contract_address: if (add_margin_is_wrapped) {
                            collateral_asset
                        } else {
                            debt_asset
                        }
                    }
                        .transferFrom(user, get_contract_address(), add_margin.into()),
                    "transfer-failed"
                );

                add_margin
            };

            // flashloan lever_amount
            handle_delta(core, debt_asset, i129 { mag: lever_amount, sign: true }, get_contract_address());

            IERC20Dispatcher { contract_address: debt_asset }
                .approve(
                    collateral_asset,
                    (if (add_margin_is_wrapped) {
                        lever_amount
                    } else {
                        lever_amount + margin_amount
                    })
                        .into()
                );

            // exclude margin_amount if margin token is already the wrapped token
            let mut wrapped_amount = I4626Dispatcher { contract_address: collateral_asset }
                .deposit(
                    if add_margin_is_wrapped {
                        lever_amount.into()
                    } else {
                        (margin_amount + lever_amount).into()
                    },
                    get_contract_address()
                );

            if add_margin_is_wrapped {
                wrapped_amount += margin_amount.into();
            }

            IERC20Dispatcher { contract_address: collateral_asset }
                .approve(pool, wrapped_amount);

            let UpdatePositionResponse { collateral_delta, debt_delta, .. } = pool_dispatcher
                .modify_position(
                    ModifyPositionParams {
                        collateral_asset,
                        debt_asset,
                        user,
                        collateral: Amount {
                            amount_type: vesu::data_model::AmountType::Delta,
                            denomination: AmountDenomination::Assets,
                            value: I257Trait::new(wrapped_amount.into(), false)
                        },
                        debt: Amount {
                            amount_type: vesu::data_model::AmountType::Delta,
                            denomination: AmountDenomination::Assets,
                            value: I257Trait::new(lever_amount.into(), false)
                        },
                        data: ArrayTrait::new().span()
                    }
                );

            assert!(lever_amount.into() == debt_delta.abs(), "invalid-debt-delta");

            handle_delta(core, debt_asset, i129 { mag: lever_amount, sign: false }, get_contract_address());

            self
                .emit(
                    IncreaseLever {
                        pool,
                        collateral_asset,
                        debt_asset,
                        user,
                        margin: margin_amount.into(),
                        collateral_delta: collateral_delta.abs(),
                        debt_delta: debt_delta.abs()
                    }
                );

            return ModifyLeverResponse {
                collateral_delta: collateral_delta,
                debt_delta: debt_delta,
                margin_delta: I257Trait::new(margin_amount.into(), false)
            };
        }

        fn decrease_lever(
            ref self: ContractState, decrease_lever_params: DecreaseLeverParams
        ) -> ModifyLeverResponse {
            let core = self.core.read();

            let DecreaseLeverParams {
                pool,
                collateral_asset,
                debt_asset,
                user,
                sub_margin,
                recipient,
                mut lever_swap,
                lever_swap_limit_amount,
                lever_swap_weights,
                mut withdraw_swap,
                withdraw_swap_limit_amount,
                withdraw_swap_weights,
                close_position,
            } = decrease_lever_params;

            let pool_dispatcher = IPoolDispatcher { contract_address: pool };

            // Determine actual debt asset from the 4626 vault
            let underlying_asset = I4626Dispatcher { contract_address: collateral_asset }.asset();
            assert!(debt_asset == underlying_asset, "invalid-debt-asset");

            let mut position_to_close = Position { collateral_shares: 0, nominal_debt: 0 };

            if close_position {
                assert_empty_token_amounts(lever_swap.clone());

                let (position, _, _) = pool_dispatcher.position(collateral_asset, debt_asset, user);
                position_to_close = position;

                // apply weights to lever_swap token amounts
                lever_swap =
                    apply_weights(lever_swap, lever_swap_weights, i129 { mag: position.nominal_debt.try_into().unwrap(), sign: true });
                assert!(sub_margin == 0, "invalid-sub-margin-for-close-position");
            }

            // Withdraw collateral (wrapped tokens) from pool
            let UpdatePositionResponse { collateral_delta, debt_delta, .. } = pool_dispatcher
                .modify_position(
                    ModifyPositionParams {
                        collateral_asset,
                        debt_asset,
                        user,
                        collateral: if close_position {
                            Amount {
                                denomination: AmountDenomination::Native,
                                value: I257Trait::new(position_to_close.collateral_shares, true),
                                amount_type: vesu::data_model::AmountType::Delta,
                            }
                        } else {
                            Amount {
                                denomination: AmountDenomination::Assets,
                                value: I257Trait::new((lever_swap_limit_amount + sub_margin).into(), true),
                                amount_type: vesu::data_model::AmountType::Delta,
                            }
                        },
                        debt: if close_position {
                            Amount {
                                denomination: AmountDenomination::Native,
                                value: I257Trait::new(position_to_close.nominal_debt, true),
                                amount_type: vesu::data_model::AmountType::Delta,
                            }
                        } else {
                            Amount {
                                denomination: AmountDenomination::Assets,
                                value: I257Trait::new(lever_swap_limit_amount.into(), true),
                                amount_type: vesu::data_model::AmountType::Delta,
                            }
                        },
                        data: ArrayTrait::new().span()
                    },
                );

            // Redeem the withdrawn wrapped tokens (e.g. xSTRK) for the underlying asset (e.g. STRK)
            let withdrawn_collateral = collateral_delta.abs().try_into().unwrap();
            IERC20Dispatcher { contract_address: collateral_asset }
                .approve(collateral_asset, withdrawn_collateral);
            let redeemed_amount = I4626Dispatcher { contract_address: collateral_asset }
                .redeem(withdrawn_collateral, get_contract_address(), get_contract_address());

            // Repay the debt
            let debt_to_repay: u128 = debt_delta.abs().try_into().unwrap();
            handle_delta(
                core, debt_asset, i129 { mag: debt_to_repay, sign: false }, get_contract_address(),
            );

            // Remaining after debt repayment is the user's margin
            let residual: u256 = redeemed_amount - debt_to_repay.into();

            if residual > 0 {
                // swap residual / margin collateral amount to arbitrary asset and handle delta
                assert_empty_token_amounts(withdraw_swap.clone());

                // apply weights to withdraw_swap token amounts
                withdraw_swap =
                    apply_weights(withdraw_swap, withdraw_swap_weights, i129 { mag: residual.try_into().unwrap(), sign: true });

                // debt_asset to arbitrary_asset
                let (collateral_margin_amount, out_amount) = swap(core, withdraw_swap.clone(), withdraw_swap_limit_amount);

                handle_delta(
                    self.core.read(),
                    collateral_margin_amount.token,
                    i129 { mag: collateral_margin_amount.amount.mag, sign: false },
                    get_contract_address(),
                );
                handle_delta(
                    self.core.read(), out_amount.token, i129 { mag: out_amount.amount.mag, sign: true }, recipient,
                );

                self
                    .emit(
                        DecreaseLever {
                            pool,
                            collateral_asset,
                            debt_asset,
                            user,
                            collateral_delta: collateral_delta.abs(),
                            debt_delta: debt_delta.abs(),
                            margin_amount: out_amount.amount.mag.into(),
                        }
                    );

                return ModifyLeverResponse {
                    collateral_delta: collateral_delta,
                    debt_delta: debt_delta,
                    margin_delta: I257Trait::new(out_amount.amount.mag.into(), true),
                };
            }

            self
                .emit(
                    DecreaseLever {
                        pool,
                        collateral_asset,
                        debt_asset,
                        user,
                        collateral_delta: collateral_delta.abs(),
                        debt_delta: debt_delta.abs(),
                        margin_amount: 0,
                    }
                );

            return ModifyLeverResponse {
                collateral_delta: collateral_delta,
                debt_delta: debt_delta,
                margin_delta: I257Trait::new(0, true),
            };
        }
    }

    #[abi(embed_v0)]
    impl LockerImpl of ILocker<ContractState> {
        fn locked(ref self: ContractState, id: u32, mut data: Span<felt252>) -> Span<felt252> {
            let core = self.core.read();

            // asserts that caller is core
            let modify_lever_params: ModifyLeverParams = consume_callback_data(core, data);
            let modify_lever_response = match modify_lever_params.action {
                ModifyLeverAction::IncreaseLever(params) => self.increase_lever(params),
                ModifyLeverAction::DecreaseLever(params) => self.decrease_lever(params),
            };

            let mut data: Array<felt252> = array![];
            Serde::serialize(@modify_lever_response, ref data);
            data.span()
        }
    }

    #[abi(embed_v0)]
    impl Multiply4626Impl of IMultiply4626<ContractState> {
        fn modify_lever(
            ref self: ContractState, modify_lever_params: ModifyLeverParams
        ) -> ModifyLeverResponse {
            let user = match modify_lever_params.clone().action {
                ModifyLeverAction::IncreaseLever(params) => params.user,
                ModifyLeverAction::DecreaseLever(params) => params.user,
            };
            assert!(user == get_caller_address(), "caller-not-user");
            call_core_with_callback(self.core.read(), @modify_lever_params)
        }
    }
}
