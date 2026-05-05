#[cfg(test)]
mod Test_Referrals {
    use snforge_std::{
        ContractClassTrait, DeclareResultTrait, EventSpyAssertionsTrait, declare, spy_events,
        start_cheat_caller_address, stop_cheat_caller_address,
    };
    use starknet::ContractAddress;
    use vesu_v2_periphery::referrals::{IReferralTaggerDispatcher, IReferralTaggerDispatcherTrait, ReferralTagger};

    fn deploy() -> IReferralTaggerDispatcher {
        let class = declare("ReferralTagger").unwrap().contract_class();
        let (address, _) = class.deploy(@array![]).unwrap();
        IReferralTaggerDispatcher { contract_address: address }
    }

    #[test]
    fn tag_emits_event_with_caller_and_code() {
        let tagger = deploy();
        let alice: ContractAddress = 'ALICE'.try_into().unwrap();
        let code: felt252 = 'PROMO_X';

        let mut spy = spy_events();
        start_cheat_caller_address(tagger.contract_address, alice);
        tagger.tag(code);
        stop_cheat_caller_address(tagger.contract_address);

        spy
            .assert_emitted(
                @array![
                    (
                        tagger.contract_address,
                        ReferralTagger::Event::Tagged(ReferralTagger::Tagged { user: alice, code }),
                    ),
                ],
            );
    }

    #[test]
    fn different_callers_produce_different_user_keys() {
        let tagger = deploy();
        let alice: ContractAddress = 'ALICE'.try_into().unwrap();
        let bob: ContractAddress = 'BOB'.try_into().unwrap();
        let code: felt252 = 'PROMO_X';

        let mut spy = spy_events();

        start_cheat_caller_address(tagger.contract_address, alice);
        tagger.tag(code);
        stop_cheat_caller_address(tagger.contract_address);

        start_cheat_caller_address(tagger.contract_address, bob);
        tagger.tag(code);
        stop_cheat_caller_address(tagger.contract_address);

        spy
            .assert_emitted(
                @array![
                    (
                        tagger.contract_address,
                        ReferralTagger::Event::Tagged(ReferralTagger::Tagged { user: alice, code }),
                    ),
                    (
                        tagger.contract_address,
                        ReferralTagger::Event::Tagged(ReferralTagger::Tagged { user: bob, code }),
                    ),
                ],
            );
    }

    #[test]
    fn same_caller_can_tag_multiple_codes() {
        let tagger = deploy();
        let alice: ContractAddress = 'ALICE'.try_into().unwrap();
        let code_a: felt252 = 'PROMO_A';
        let code_b: felt252 = 'PROMO_B';

        let mut spy = spy_events();
        start_cheat_caller_address(tagger.contract_address, alice);
        tagger.tag(code_a);
        tagger.tag(code_b);
        stop_cheat_caller_address(tagger.contract_address);

        spy
            .assert_emitted(
                @array![
                    (
                        tagger.contract_address,
                        ReferralTagger::Event::Tagged(ReferralTagger::Tagged { user: alice, code: code_a }),
                    ),
                    (
                        tagger.contract_address,
                        ReferralTagger::Event::Tagged(ReferralTagger::Tagged { user: alice, code: code_b }),
                    ),
                ],
            );
    }
}
