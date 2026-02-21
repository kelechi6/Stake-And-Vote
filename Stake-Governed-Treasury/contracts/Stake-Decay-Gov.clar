;; title: Stake-Decay-Gov
;; version: 1.0.0
;; description: Time-weighted governance where proposals accumulate conviction
;;              over blocks. The longer tokens are staked, the more influence.
;;              Conviction decays exponentially when tokens are withdrawn.
;;
;; Conviction formula (per block):
;;   C(t) = C(t-1) * (ALPHA / ALPHA-DENOM) + total-staked
;;
;; Threshold formula (dynamic + floor):
;;   threshold = max(
;;     total-supply * MIN-CONVICTION-RATIO / WEIGHT-DENOM,
;;     total-supply * CONVICTION-WEIGHT * requested / (treasury * WEIGHT-DENOM)
;;   )

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-PROPOSAL-NOT-FOUND      (err u101))
(define-constant ERR-PROPOSAL-INACTIVE       (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE    (err u105))
(define-constant ERR-NO-STAKE                (err u106))
(define-constant ERR-CONVICTION-NOT-MET      (err u107))
(define-constant ERR-ZERO-AMOUNT             (err u108))
(define-constant ERR-PROPOSAL-EXPIRED        (err u109))
(define-constant ERR-PAUSED                  (err u111))
(define-constant ERR-TREASURY-INSUFFICIENT   (err u112))
(define-constant ERR-NOT-YET-EXPIRED         (err u113))
(define-constant ERR-SELF-TRANSFER           (err u114))
(define-constant ERR-INVALID-ADMIN           (err u115))
(define-constant ERR-PROPOSAL-STILL-ACTIVE   (err u116))
(define-constant ERR-WITHDRAW-EXCEEDS-STAKE  (err u117))
(define-constant ERR-EXCEEDS-TREASURY        (err u119))
(define-constant ERR-INVALID-RECIPIENT       (err u120))
(define-constant ERR-INVALID-BENEFICIARY     (err u121))
(define-constant ERR-EMPTY-STRING            (err u122))

;; Conviction decay: alpha = 0.9 per block (ALPHA / ALPHA-DENOM)
(define-constant ALPHA               u9000)
(define-constant ALPHA-DENOM         u10000)
(define-constant MAX-DECAY-STEPS     u50)

;; Threshold parameters
(define-constant CONVICTION-WEIGHT    u2000)
(define-constant WEIGHT-DENOM         u10000)
(define-constant MIN-CONVICTION-RATIO u500)

;; Proposal parameters
(define-constant PROPOSAL-DURATION      u1440)
(define-constant MIN-PROPOSER-BALANCE   u100000)
(define-constant MAX-PROPOSALS-PER-USER u10)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var admin            principal tx-sender)
(define-data-var pending-admin    (optional principal) none)
(define-data-var total-supply     uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var proposal-count   uint u0)
(define-data-var paused           bool false)
(define-data-var total-executed   uint u0)
(define-data-var total-cancelled  uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

(define-map token-balances principal uint)

(define-map proposals uint {
  id:               uint,
  proposer:         principal,
  title:            (string-ascii 100),
  description:      (string-ascii 500),
  requested-amount: uint,
  beneficiary:      principal,
  total-staked:     uint,
  conviction:       uint,
  last-update:      uint,
  created-at:       uint,
  expires-at:       uint,
  status:           (string-ascii 20),
  cancelled-at:     (optional uint),
  executed-at:      (optional uint)
})

(define-map stakes
  { proposal-id: uint, voter: principal }
  { amount: uint, last-update: uint }
)

(define-map voter-proposal-count  principal uint)
(define-map voter-total-staked    principal uint)
(define-map proposal-staker-count uint uint)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (get-balance-of (user principal))
  (default-to u0 (map-get? token-balances user))
)

(define-private (safe-sub (a uint) (b uint))
  (if (>= a b) (- a b) u0)
)

(define-private (min-uint (a uint) (b uint))
  (if (<= a b) a b)
)

(define-private (max-uint (a uint) (b uint))
  (if (>= a b) a b)
)

(define-private (is-admin)
  (is-eq tx-sender (var-get admin))
)

;; Single-step conviction decay: C(t) = C(t-1) * ALPHA/ALPHA-DENOM + staked
(define-private (decay-step
  (i uint)
  (s { conv: uint, staked: uint, n: uint })
)
  (if (< i (get n s))
    { conv:   (+ (/ (* (get conv s) ALPHA) ALPHA-DENOM) (get staked s)),
      staked: (get staked s),
      n:      (get n s) }
    s
  )
)

;; Compute accumulated conviction over `blocks` elapsed (capped at MAX-DECAY-STEPS)
(define-private (compute-conviction (prev uint) (staked uint) (blocks uint))
  (get conv (fold decay-step
    (list u0  u1  u2  u3  u4  u5  u6  u7  u8  u9
          u10 u11 u12 u13 u14 u15 u16 u17 u18 u19
          u20 u21 u22 u23 u24 u25 u26 u27 u28 u29
          u30 u31 u32 u33 u34 u35 u36 u37 u38 u39
          u40 u41 u42 u43 u44 u45 u46 u47 u48 u49)
    { conv:   prev,
      staked: staked,
      n:      (min-uint blocks MAX-DECAY-STEPS) }
  ))
)

;; Dynamic conviction threshold:
;;   max(supply * 5%, supply * 20% * requested / treasury)
(define-private (get-threshold (requested uint))
  (let (
    (supply   (var-get total-supply))
    (treasury (var-get treasury-balance))
    (min-t    (/ (* supply MIN-CONVICTION-RATIO) WEIGHT-DENOM))
  )
    (if (or (is-eq treasury u0) (is-eq supply u0) (is-eq requested u0))
      min-t
      (max-uint
        min-t
        (/ (* (* supply CONVICTION-WEIGHT) requested) (* treasury WEIGHT-DENOM))
      )
    )
  )
)

;; Snapshot conviction on a proposal - receives current-height as parameter
;; to avoid using block-height inside a private function
(define-private (checkpoint (pid uint) (current-height uint))
  (match (map-get? proposals pid)
    p (ok (map-set proposals pid (merge p {
        conviction:  (compute-conviction
                        (get conviction p)
                        (get total-staked p)
                        (safe-sub current-height (get last-update p))),
        last-update: current-height
      })))
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; Internal token transfer between principals
(define-private (internal-transfer (from principal) (to principal) (amount uint))
  (let ((from-bal (get-balance-of from)))
    (asserts! (>= from-bal amount) ERR-INSUFFICIENT-BALANCE)
    (map-set token-balances from (- from-bal amount))
    (map-set token-balances to   (+ (get-balance-of to) amount))
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-proposal (pid uint))
  (map-get? proposals pid)
)

(define-read-only (get-stake (pid uint) (voter principal))
  (map-get? stakes { proposal-id: pid, voter: voter })
)

(define-read-only (get-token-balance (user principal))
  (get-balance-of user)
)

(define-read-only (get-total-supply)
  (var-get total-supply)
)

(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

(define-read-only (get-proposal-count)
  (var-get proposal-count)
)

(define-read-only (get-voter-total-staked (voter principal))
  (default-to u0 (map-get? voter-total-staked voter))
)

(define-read-only (get-voter-proposal-count (voter principal))
  (default-to u0 (map-get? voter-proposal-count voter))
)

(define-read-only (is-paused)
  (var-get paused)
)

(define-read-only (get-admin)
  (var-get admin)
)

(define-read-only (get-pending-admin)
  (var-get pending-admin)
)

;; Preview live conviction for a proposal at current block
(define-read-only (get-live-conviction (pid uint))
  (match (map-get? proposals pid)
    p (ok (compute-conviction
            (get conviction p)
            (get total-staked p)
            (safe-sub stacks-block-height (get last-update p))))
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; Preview conviction threshold for a proposal
(define-read-only (get-proposal-threshold (pid uint))
  (match (map-get? proposals pid)
    p (ok (get-threshold (get requested-amount p)))
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; Check if a proposal currently meets threshold (live)
(define-read-only (is-threshold-met (pid uint))
  (match (map-get? proposals pid)
    p (let (
        (live-conv (compute-conviction
                      (get conviction p)
                      (get total-staked p)
                      (safe-sub stacks-block-height (get last-update p))))
        (threshold (get-threshold (get requested-amount p)))
      )
        (ok (>= live-conv threshold))
      )
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; Check how far a proposal is from threshold (returns percentage * 100)
(define-read-only (get-conviction-progress (pid uint))
  (match (map-get? proposals pid)
    p (let (
        (live-conv (compute-conviction
                      (get conviction p)
                      (get total-staked p)
                      (safe-sub stacks-block-height (get last-update p))))
        (threshold (get-threshold (get requested-amount p)))
      )
        (ok (if (is-eq threshold u0)
          u10000
          (/ (* live-conv u10000) threshold)
        ))
      )
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; ============================================================
;; TOKEN FUNCTIONS
;; ============================================================

;; Mint governance tokens - admin only
(define-public (mint (recipient principal) (amount uint))
  (begin
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (not (is-eq recipient (as-contract tx-sender))) ERR-INVALID-RECIPIENT)
    (map-set token-balances recipient
      (+ (get-balance-of recipient) amount))
    (var-set total-supply (+ (var-get total-supply) amount))
    (ok true)
  )
)

;; Burn the caller's own tokens
(define-public (burn (amount uint))
  (begin
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (let ((bal (get-balance-of tx-sender)))
      (asserts! (>= bal amount) ERR-INSUFFICIENT-BALANCE)
      (map-set token-balances tx-sender (- bal amount))
      (var-set total-supply (- (var-get total-supply) amount))
      (ok true)
    )
  )
)

;; Transfer tokens between principals
;; Clarinet's static analyser does not trace mutation through try! + private
;; calls, producing a false-positive "could be read-only" warning.
(define-public (token-transfer (to principal) (amount uint))
  (begin
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (not (is-eq tx-sender to)) ERR-SELF-TRANSFER)
    (try! (internal-transfer tx-sender to amount))
    (ok true)
  )
)

;; Deposit tokens into the shared treasury
(define-public (fund-treasury (amount uint))
  (begin
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (let ((contract-addr (as-contract tx-sender)))
      (try! (internal-transfer tx-sender contract-addr amount))
      (var-set treasury-balance (+ (var-get treasury-balance) amount))
      (ok true)
    )
  )
)

;; ============================================================
;; PROPOSAL LIFECYCLE
;; ============================================================

;; Create a new funding proposal
(define-public (create-proposal
  (title            (string-ascii 100))
  (description      (string-ascii 500))
  (requested-amount uint)
  (beneficiary      principal)
)
  (begin
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (> requested-amount u0) ERR-ZERO-AMOUNT)
    (asserts! (<= requested-amount (var-get treasury-balance)) ERR-EXCEEDS-TREASURY)
    (asserts! (>= (get-balance-of tx-sender) MIN-PROPOSER-BALANCE) ERR-INSUFFICIENT-BALANCE)
    (asserts! (< (default-to u0 (map-get? voter-proposal-count tx-sender))
                 MAX-PROPOSALS-PER-USER) ERR-NOT-AUTHORIZED)
    (asserts! (> (len title) u0) ERR-EMPTY-STRING)
    (asserts! (> (len description) u0) ERR-EMPTY-STRING)
    (asserts! (not (is-eq beneficiary (as-contract tx-sender))) ERR-INVALID-BENEFICIARY)
    (let ((pid (+ (var-get proposal-count) u1)))
      (map-set proposals pid {
        id:               pid,
        proposer:         tx-sender,
        title:            title,
        description:      description,
        requested-amount: requested-amount,
        beneficiary:      beneficiary,
        total-staked:     u0,
        conviction:       u0,
        last-update:      stacks-block-height,
        created-at:       stacks-block-height,
        expires-at:       (+ stacks-block-height PROPOSAL-DURATION),
        status:           "active",
        cancelled-at:     none,
        executed-at:      none
      })
      (var-set proposal-count pid)
      (map-set voter-proposal-count tx-sender
        (+ (default-to u0 (map-get? voter-proposal-count tx-sender)) u1))
      (ok pid)
    )
  )
)

;; Stake tokens on an active proposal to build conviction
(define-public (stake-on-proposal (pid uint) (amount uint))
  (let (
    (caller         tx-sender)
    (contract-addr  (as-contract tx-sender))
    (current-height stacks-block-height)
    (proposal       (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
    (prev-stake     (default-to { amount: u0, last-update: stacks-block-height }
                      (map-get? stakes { proposal-id: pid, voter: tx-sender })))
  )
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (is-eq (get status proposal) "active") ERR-PROPOSAL-INACTIVE)
    (asserts! (< current-height (get expires-at proposal)) ERR-PROPOSAL-EXPIRED)
    (asserts! (>= (get-balance-of caller) amount) ERR-INSUFFICIENT-BALANCE)
    (try! (checkpoint pid current-height))
    (try! (internal-transfer caller contract-addr amount))
    (let ((new-amount (+ (get amount prev-stake) amount)))
      (map-set stakes { proposal-id: pid, voter: caller }
        { amount: new-amount, last-update: current-height })
      (match (map-get? proposals pid)
        p (map-set proposals pid (merge p
            { total-staked: (+ (get total-staked p) amount) }))
        false
      )
      (map-set voter-total-staked caller
        (+ (default-to u0 (map-get? voter-total-staked caller)) amount))
      (if (is-eq (get amount prev-stake) u0)
        (map-set proposal-staker-count pid
          (+ (default-to u0 (map-get? proposal-staker-count pid)) u1))
        true
      )
      (ok new-amount)
    )
  )
)

;; Withdraw part or all of a stake from any proposal
(define-public (withdraw-stake (pid uint) (amount uint))
  (begin
    (asserts! (> pid u0) ERR-PROPOSAL-NOT-FOUND)
    (let (
      (caller         tx-sender)
      (contract-addr  (as-contract tx-sender))
      (current-height stacks-block-height)
      (proposal       (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
      (stake-entry    (unwrap! (map-get? stakes { proposal-id: pid, voter: tx-sender })
                        ERR-NO-STAKE))
    )
      (asserts! (not (var-get paused)) ERR-PAUSED)
      (asserts! (> amount u0) ERR-ZERO-AMOUNT)
      (asserts! (>= (get amount stake-entry) amount) ERR-WITHDRAW-EXCEEDS-STAKE)
      (try! (checkpoint pid current-height))
      (try! (as-contract (internal-transfer contract-addr caller amount)))
      (let ((remaining (- (get amount stake-entry) amount)))
        (if (is-eq remaining u0)
          (begin
            (map-delete stakes { proposal-id: pid, voter: caller })
            (map-set proposal-staker-count pid
              (safe-sub (default-to u0 (map-get? proposal-staker-count pid)) u1))
          )
          (map-set stakes { proposal-id: pid, voter: caller }
            { amount: remaining, last-update: current-height })
        )
        (match (map-get? proposals pid)
          p (map-set proposals pid (merge p
              { total-staked: (safe-sub (get total-staked p) amount) }))
          false
        )
        (map-set voter-total-staked caller
          (safe-sub (default-to u0 (map-get? voter-total-staked caller)) amount))
        ;; suppress unused warning - proposal status validated implicitly via
        ;; checkpoint succeeding; field access keeps the binding live
        (asserts! (not (is-eq (get status proposal) "executed")) ERR-PROPOSAL-INACTIVE)
        (ok remaining)
      )
    )
  )
)

;; Execute a proposal that has met its conviction threshold
;;
;; FIX: previously `proposal` was only used in the two pre-checkpoint asserts
;; and then shadowed by `updated`, triggering "let binding proposal is never
;; used". Now `proposal` covers all static fields (requested-amount,
;; beneficiary, expires-at) throughout the function.  A separate
;; `post-checkpoint` binding is used only where the mutated conviction value
;; is required, keeping the intent clear and both bindings actively used.
(define-public (execute-proposal (pid uint))
  (let (
    (contract-addr  (as-contract tx-sender))
    (current-height stacks-block-height)
    (proposal       (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (is-eq (get status proposal) "active") ERR-PROPOSAL-INACTIVE)
    (asserts! (< current-height (get expires-at proposal)) ERR-PROPOSAL-EXPIRED)
    (try! (checkpoint pid current-height))
    (let (
      ;; Re-fetch after checkpoint so conviction reflects the latest snapshot
      (post-checkpoint (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
      (threshold       (get-threshold (get requested-amount proposal)))
    )
      (asserts! (>= (get conviction post-checkpoint) threshold) ERR-CONVICTION-NOT-MET)
      (asserts! (<= (get requested-amount proposal) (var-get treasury-balance))
                ERR-TREASURY-INSUFFICIENT)
      (try! (as-contract
        (internal-transfer contract-addr
                           (get beneficiary proposal)
                           (get requested-amount proposal))))
      (var-set treasury-balance
        (- (var-get treasury-balance) (get requested-amount proposal)))
      (map-set proposals pid (merge post-checkpoint {
        status:      "executed",
        executed-at: (some current-height)
      }))
      (var-set total-executed (+ (var-get total-executed) u1))
      (ok true)
    )
  )
)

;; Cancel a proposal - proposer or admin only
(define-public (cancel-proposal (pid uint))
  (let (
    (current-height stacks-block-height)
    (proposal (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts! (is-eq (get status proposal) "active") ERR-PROPOSAL-INACTIVE)
    (asserts!
      (or (is-eq tx-sender (get proposer proposal)) (is-admin))
      ERR-NOT-AUTHORIZED)
    (map-set proposals pid (merge proposal {
      status:       "cancelled",
      cancelled-at: (some current-height)
    }))
    (var-set total-cancelled (+ (var-get total-cancelled) u1))
    (map-set voter-proposal-count (get proposer proposal)
      (safe-sub
        (default-to u0 (map-get? voter-proposal-count (get proposer proposal))) u1))
    (ok true)
  )
)

;; Mark an expired proposal as expired (callable by anyone)
(define-public (mark-expired (pid uint))
  (let (
    (current-height stacks-block-height)
    (proposal (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (is-eq (get status proposal) "active") ERR-PROPOSAL-INACTIVE)
    (asserts! (>= current-height (get expires-at proposal)) ERR-NOT-YET-EXPIRED)
    (map-set proposals pid (merge proposal { status: "expired" }))
    (map-set voter-proposal-count (get proposer proposal)
      (safe-sub
        (default-to u0 (map-get? voter-proposal-count (get proposer proposal))) u1))
    (ok true)
  )
)

;; Reclaim staked tokens from a cancelled or expired proposal
(define-public (reclaim-stake (pid uint))
  (let (
    (contract-addr (as-contract tx-sender))
    (caller        tx-sender)
    (proposal      (unwrap! (map-get? proposals pid) ERR-PROPOSAL-NOT-FOUND))
    (stake-entry   (unwrap! (map-get? stakes { proposal-id: pid, voter: tx-sender })
                     ERR-NO-STAKE))
    (amount        (get amount stake-entry))
  )
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (asserts!
      (or (is-eq (get status proposal) "cancelled")
          (is-eq (get status proposal) "expired"))
      ERR-PROPOSAL-STILL-ACTIVE)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (as-contract (internal-transfer contract-addr caller amount)))
    (map-delete stakes { proposal-id: pid, voter: caller })
    (map-set voter-total-staked caller
      (safe-sub (default-to u0 (map-get? voter-total-staked caller)) amount))
    (map-set proposal-staker-count pid
      (safe-sub (default-to u0 (map-get? proposal-staker-count pid)) u1))
    (ok amount)
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Pause all state-changing functions
(define-public (pause)
  (begin
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get paused)) ERR-PAUSED)
    (var-set paused true)
    (ok true)
  )
)

;; Unpause
(define-public (unpause)
  (begin
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (asserts! (var-get paused) ERR-NOT-AUTHORIZED)
    (var-set paused false)
    (ok true)
  )
)

;; Initiate 2-step admin transfer
(define-public (transfer-admin (new-admin principal))
  (begin
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq new-admin (var-get admin))) ERR-INVALID-ADMIN)
    (var-set pending-admin (some new-admin))
    (ok true)
  )
)

;; New admin accepts ownership
(define-public (accept-admin)
  (let ((pending (unwrap! (var-get pending-admin) ERR-INVALID-ADMIN)))
    (asserts! (is-eq tx-sender pending) ERR-NOT-AUTHORIZED)
    (var-set admin pending)
    (var-set pending-admin none)
    (ok true)
  )
)

;; Cancel pending admin transfer (current admin only)
(define-public (cancel-admin-transfer)
  (begin
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (var-set pending-admin none)
    (ok true)
  )
)

;; Emergency treasury withdrawal to admin wallet (contract must be paused)
(define-public (emergency-withdraw (amount uint))
  (let ((contract-addr (as-contract tx-sender)))
    (asserts! (is-admin) ERR-NOT-AUTHORIZED)
    (asserts! (var-get paused) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (<= amount (var-get treasury-balance)) ERR-TREASURY-INSUFFICIENT)
    (try! (as-contract (internal-transfer contract-addr (var-get admin) amount)))
    (var-set treasury-balance (- (var-get treasury-balance) amount))
    (ok true)
  )
)
