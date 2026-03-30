use starknet::ContractAddress;

#[starknet::interface]
trait IStarkgateERC20<TContractState> {
    fn permissioned_mint(ref self: TContractState, account: ContractAddress, amount: u256);
}

#[cfg(test)]
mod Test_Multiply4626 {
    use alexandria_math::i257::I257Trait;
    use core::num::traits::Zero;
    use ekubo::interfaces::core::ICoreDispatcher;
    use ekubo::interfaces::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
    use ekubo::types::i129::i129;
    use ekubo::types::keys::PoolKey;
    use snforge_std::{load, start_cheat_caller_address, stop_cheat_caller_address};
    #[feature("deprecated-starknet-consts")]
    use starknet::{ContractAddress, contract_address_const, get_contract_address};
    use vesu::data_model::{Amount, AmountDenomination, ModifyPositionParams};
    use vesu::pool::{IPoolDispatcher, IPoolDispatcherTrait};
    use vesu::test::setup_v2::deploy_with_args;
    use vesu::units::{SCALE, SCALE_128};
    use vesu_v2_periphery::multiply4626::{
        IncreaseLeverParams, IMultiply4626Dispatcher, IMultiply4626DispatcherTrait,
        ModifyLeverAction, ModifyLeverParams, DecreaseLeverParams,
        I4626Dispatcher, I4626DispatcherTrait,
    };
    use vesu_v2_periphery::swap::{RouteNode, Swap, TokenAmount};
    use super::{IStarkgateERC20Dispatcher, IStarkgateERC20DispatcherTrait};

    const MIN_SQRT_RATIO_LIMIT: u256 = 18446748437148339061;
    const MAX_SQRT_RATIO_LIMIT: u256 = 6277100250585753475930931601400621808602321654880405518632;

    struct TestConfig {
        ekubo: ICoreDispatcher,
        pool: IPoolDispatcher,
        multiply4626: IMultiply4626Dispatcher,
        pool_key: PoolKey,
        strk: IERC20Dispatcher,
        xstrk: IERC20Dispatcher,
        user: ContractAddress,
    }

    fn setup() -> TestConfig {
        let user = contract_address_const::<0x12345>();

        let ekubo = ICoreDispatcher {
            contract_address: contract_address_const::<
                0x00000005dd3d2f4429af886cd1a3b08228e05f6ed7ef111601554d1ae1b291f6,
            >(),
        };

        let multiply4626 = IMultiply4626Dispatcher {
            contract_address: deploy_with_args("Multiply4626", array![ekubo.contract_address.into()]),
        };

        // STRK token on Starknet mainnet
        let strk = IERC20Dispatcher {
            contract_address: contract_address_const::<
                0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d,
            >(),
        };

        // xSTRK (Endur LST) on Starknet mainnet
        let xstrk = IERC20Dispatcher {
            contract_address: contract_address_const::<
                0x028d709c875c0ceac3dce7065bec5328186dc89fe254527084d1689910954b0a,
            >(),
        };

        // Vesu pool that supports xSTRK/STRK
        let pool = IPoolDispatcher {
            contract_address: contract_address_const::<
                0x02545b2e5d519fc230e9cd781046d3a64e092114f07e44771e0d719d148571e3,
            >(),
        };

        let pool_key = PoolKey {
            token0: strk.contract_address,
            token1: xstrk.contract_address,
            fee: 170141183460469235273462165868118016,
            tick_spacing: 1000,
            extension: contract_address_const::<0x0>(),
        };

        // Mint STRK to user for testing
        let loaded = load(strk.contract_address, selector!("permitted_minter"), 1);
        let minter: ContractAddress = (*loaded[0]).try_into().unwrap();
        start_cheat_caller_address(strk.contract_address, minter);
        IStarkgateERC20Dispatcher { contract_address: strk.contract_address }
            .permissioned_mint(user, 100 * SCALE);
        stop_cheat_caller_address(strk.contract_address);

        // Seed liquidity: LP deposits STRK into the pool
        let lp = contract_address_const::<0xLP>();

        // Mint STRK to LP
        start_cheat_caller_address(strk.contract_address, minter);
        IStarkgateERC20Dispatcher { contract_address: strk.contract_address }
            .permissioned_mint(lp, 1000 * SCALE);
        stop_cheat_caller_address(strk.contract_address);

        // LP stakes STRK to get xSTRK, then deposits xSTRK as collateral
        // For simplicity in fork tests, we just deposit STRK directly as debt asset liquidity
        start_cheat_caller_address(strk.contract_address, lp);
        strk.approve(pool.contract_address, 1000 * SCALE);
        stop_cheat_caller_address(strk.contract_address);

        start_cheat_caller_address(pool.contract_address, lp);
        pool
            .modify_position(
                ModifyPositionParams {
                    collateral_asset: strk.contract_address,
                    debt_asset: xstrk.contract_address,
                    user: lp,
                    collateral: Amount {
                        denomination: AmountDenomination::Assets,
                        value: (100 * SCALE).into(),
                        amount_type: vesu::data_model::AmountType::Delta,
                    },
                    debt: Default::default(),
                    data: ArrayTrait::new().span(),
                },
            );
        stop_cheat_caller_address(pool.contract_address);

        let test_config = TestConfig {
            ekubo, pool, multiply4626, pool_key, strk, xstrk, user,
        };

        test_config
    }

    #[test]
    #[fork("Mainnet")]
    fn test_increase_lever_with_underlying_margin() {
        let TestConfig { pool, multiply4626, strk, xstrk, user, .. } = setup();

        let strk_balance_before = strk.balanceOf(user);

        // User approves the multiply4626 contract to spend STRK (margin)
        start_cheat_caller_address(strk.contract_address, user);
        strk.approve(multiply4626.contract_address, 10 * SCALE);
        stop_cheat_caller_address(strk.contract_address);

        // User approves delegation to multiply4626
        start_cheat_caller_address(pool.contract_address, user);
        pool.modify_delegation(multiply4626.contract_address, true);
        stop_cheat_caller_address(pool.contract_address);

        let increase_lever_params = IncreaseLeverParams {
            pool: pool.contract_address,
            collateral_asset: xstrk.contract_address,
            user,
            add_margin: 10_000_000_000_000_000_000_u128, // 10 STRK
            add_margin_is_wrapped: false,
            lever_amount: 5_000_000_000_000_000_000_u128, // 5 STRK leverage
            margin_swap: array![],
            margin_swap_limit_amount: 0,
        };

        let modify_lever_params = ModifyLeverParams {
            action: ModifyLeverAction::IncreaseLever(increase_lever_params.clone()),
        };

        start_cheat_caller_address(multiply4626.contract_address, user);
        let response = multiply4626.modify_lever(modify_lever_params);
        stop_cheat_caller_address(multiply4626.contract_address);

        // Verify position was created
        let (position, _, _) = pool.position(xstrk.contract_address, strk.contract_address, user);
        assert!(position.collateral_shares > 0, "collateral should be positive");
        assert!(position.nominal_debt > 0, "debt should be positive");

        // Verify STRK was taken from user
        assert!(
            strk.balanceOf(user) == strk_balance_before - 10_000_000_000_000_000_000,
            "user STRK balance should decrease by margin"
        );

        // Verify response deltas are non-zero
        assert!(!response.collateral_delta.is_zero(), "collateral_delta should be non-zero");
        assert!(!response.debt_delta.is_zero(), "debt_delta should be non-zero");
    }

    #[test]
    #[fork("Mainnet")]
    fn test_increase_lever_with_wrapped_margin() {
        let TestConfig { pool, multiply4626, strk, xstrk, user, .. } = setup();

        // First, user needs some xSTRK. Stake STRK via Endur to get xSTRK.
        start_cheat_caller_address(strk.contract_address, user);
        strk.approve(xstrk.contract_address, 10 * SCALE);
        stop_cheat_caller_address(strk.contract_address);

        // Deposit STRK into xSTRK vault
        start_cheat_caller_address(xstrk.contract_address, user);
        let xstrk_received = I4626Dispatcher { contract_address: xstrk.contract_address }
            .deposit(10 * SCALE, user);
        stop_cheat_caller_address(xstrk.contract_address);

        assert!(xstrk_received > 0, "should have received xSTRK");

        let xstrk_balance_before = xstrk.balanceOf(user);

        // User approves the multiply4626 contract to spend xSTRK (wrapped margin)
        start_cheat_caller_address(xstrk.contract_address, user);
        xstrk.approve(multiply4626.contract_address, xstrk_received);
        stop_cheat_caller_address(xstrk.contract_address);

        // User approves delegation to multiply4626
        start_cheat_caller_address(pool.contract_address, user);
        pool.modify_delegation(multiply4626.contract_address, true);
        stop_cheat_caller_address(pool.contract_address);

        let margin_amount: u128 = xstrk_received.try_into().unwrap();

        let increase_lever_params = IncreaseLeverParams {
            pool: pool.contract_address,
            collateral_asset: xstrk.contract_address,
            user,
            add_margin: margin_amount,
            add_margin_is_wrapped: true,
            lever_amount: 5_000_000_000_000_000_000_u128, // 5 STRK leverage
            margin_swap: array![],
            margin_swap_limit_amount: 0,
        };

        let modify_lever_params = ModifyLeverParams {
            action: ModifyLeverAction::IncreaseLever(increase_lever_params.clone()),
        };

        start_cheat_caller_address(multiply4626.contract_address, user);
        let response = multiply4626.modify_lever(modify_lever_params);
        stop_cheat_caller_address(multiply4626.contract_address);

        // Verify position was created
        let (position, _, _) = pool.position(xstrk.contract_address, strk.contract_address, user);
        assert!(position.collateral_shares > 0, "collateral should be positive");
        assert!(position.nominal_debt > 0, "debt should be positive");

        // Verify xSTRK was taken from user
        assert!(
            xstrk.balanceOf(user) == xstrk_balance_before - xstrk_received,
            "user xSTRK balance should decrease by margin"
        );
    }

    #[test]
    #[fork("Mainnet")]
    #[should_panic(expected: "caller-not-user")]
    fn test_modify_lever_caller_not_user() {
        let TestConfig { multiply4626, pool, xstrk, user, .. } = setup();

        let attacker = contract_address_const::<0xBAD>();

        let increase_lever_params = IncreaseLeverParams {
            pool: pool.contract_address,
            collateral_asset: xstrk.contract_address,
            user,
            add_margin: 10_000_000_000_000_000_000_u128,
            add_margin_is_wrapped: false,
            lever_amount: 5_000_000_000_000_000_000_u128,
            margin_swap: array![],
            margin_swap_limit_amount: 0,
        };

        let modify_lever_params = ModifyLeverParams {
            action: ModifyLeverAction::IncreaseLever(increase_lever_params),
        };

        // Attacker tries to call modify_lever on behalf of user
        start_cheat_caller_address(multiply4626.contract_address, attacker);
        multiply4626.modify_lever(modify_lever_params);
        stop_cheat_caller_address(multiply4626.contract_address);
    }
}

