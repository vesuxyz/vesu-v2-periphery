//! ReferralTagger — stateless referral tagger.
//!
//! Append a `tag(code)` call to any user multicall to associate that
//! transaction with a referral code. The contract holds no state and emits a
//! single `Tagged` event. All correlation, attribution, and aggregation
//! happens off-chain in the indexer, which joins this event with the rest
//! of the calls in the same transaction by `transaction_hash`.
//!
//! Example client-side bundle:
//!
//!   account.execute([
//!     // 1. The user's actual intent (e.g. Vesu vToken deposit)
//!     { contractAddress: vToken, entrypoint: 'deposit',
//!       calldata: [assets, receiver] },
//!     // 2. The referral tag — same tx hash, atomic with the deposit
//!     { contractAddress: referralTagger, entrypoint: 'tag',
//!       calldata: [code] },
//!   ])
//!
//! Design constraints:
//!  - Stateless. No storage, no upgrades, no admin. Deploy once, never touch.
//!  - Unfailable. No asserts, no external calls. Bundled atomically with the
//!    user's intent, this call must never be the cause of a revert.
//!  - Caller-anchored. Attribution is to `get_caller_address()`, so a caller
//!    can only tag their own transactions.
//!  - Indexable. Both `user` and `code` are event keys, so off-chain filters
//!    can query "all tags by wallet X" or "all tags with code Y" cheaply.
//!  - Unverified codes. `code` is an arbitrary `felt252` — there is no
//!    on-chain registry of valid codes or owners. Namespace validity (which
//!    codes exist, who owns them, what they pay out) is entirely the
//!    indexer's responsibility.
//!  - Spam-tolerant. There is no rate-limit, no per-tx cap, and no on-chain
//!    de-duplication: anyone can emit any code, and a single tx can emit
//!    `Tagged` any number of times. The indexer is the trust boundary and
//!    must (a) ignore tags whose tx contains no qualifying user intent,
//!    (b) collapse repeat events within a tx (e.g. dedupe on
//!    `(tx_hash, user, code)`), and (c) decide how to count repeat tags
//!    across separate txs from the same user.

#[starknet::interface]
pub trait IReferralTagger<TContractState> {
    /// Emit a referral tag attributed to `get_caller_address()`.
    /// Always succeeds.
    fn tag(ref self: TContractState, code: felt252);
}

#[starknet::contract]
pub mod ReferralTagger {
    use starknet::event::EventEmitter;
    use starknet::{ContractAddress, get_caller_address};
    use super::IReferralTagger;

    #[storage]
    struct Storage {}

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        Tagged: Tagged,
    }

    #[derive(Drop, starknet::Event)]
    pub struct Tagged {
        #[key]
        pub user: ContractAddress,
        #[key]
        pub code: felt252,
    }

    #[abi(embed_v0)]
    impl ReferralTaggerImpl of IReferralTagger<ContractState> {
        fn tag(ref self: ContractState, code: felt252) {
            self.emit(Tagged { user: get_caller_address(), code });
        }
    }
}
