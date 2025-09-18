
;; title: governance-core
;; version: 1.0.0
;; summary: Decentralized Governance DAO Core Contract
;; description: Manages proposal lifecycle from submission to execution with built-in voting mechanisms 
;;             and token-weighted decision making. Handles member registration with stake requirements 
;;             and role-based permissions for different governance levels.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-member (err u101))
(define-constant err-proposal-not-found (err u102))
(define-constant err-proposal-expired (err u103))
(define-constant err-proposal-not-active (err u104))
(define-constant err-already-voted (err u105))
(define-constant err-insufficient-stake (err u106))
(define-constant err-invalid-quorum (err u107))
(define-constant err-proposal-failed (err u108))
(define-constant err-execution-failed (err u109))
(define-constant err-invalid-voting-power (err u110))

;; Minimum stake required to submit proposals (in microSTX)
(define-constant min-proposal-stake u1000000)

;; Minimum stake required for membership
(define-constant min-member-stake u500000)

;; Voting period in blocks (approximately 24 hours)
(define-constant voting-period u144)

;; Quorum threshold (percentage * 100)
(define-constant quorum-threshold u2000) ;; 20%

;; Data Variables
(define-data-var proposal-counter uint u0)
(define-data-var total-members uint u0)
(define-data-var total-staked uint u0)
(define-data-var contract-paused bool false)
(define-data-var treasury-balance uint u0)

;; Data Maps

;; Member registry with stake and voting power
(define-map members
  { member: principal }
  {
    stake: uint,
    voting-power: uint,
    registration-height: uint,
    delegated-to: (optional principal),
    is-active: bool
  }
)

;; Proposal storage
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    start-height: uint,
    end-height: uint,
    yes-votes: uint,
    no-votes: uint,
    total-votes: uint,
    executed: bool,
    proposal-type: (string-ascii 20),
    funding-amount: uint,
    status: (string-ascii 20)
  }
)

;; Vote tracking
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    block-height: uint
  }
)

;; Delegation mapping
(define-map delegations
  { delegator: principal, delegatee: principal }
  {
    voting-power: uint,
    active: bool
  }
)

;; Treasury allocations
(define-map treasury-allocations
  { proposal-id: uint }
  {
    amount: uint,
    recipient: principal,
    released: bool
  }
)

;; Public Functions

;; Register as a member with minimum stake
(define-public (register-member (stake-amount uint))
  (let (
    (sender tx-sender)
    (current-height block-height)
  )
    (asserts! (>= stake-amount min-member-stake) err-insufficient-stake)
    (asserts! (not (var-get contract-paused)) err-execution-failed)
    (asserts! (is-none (map-get? members { member: sender })) err-execution-failed)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount sender (as-contract tx-sender)))
    
    ;; Register member
    (map-set members
      { member: sender }
      {
        stake: stake-amount,
        voting-power: stake-amount,
        registration-height: current-height,
        delegated-to: none,
        is-active: true
      }
    )
    
    ;; Update counters
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-staked (+ (var-get total-staked) stake-amount))
    
    (ok true)
  )
)

;; Submit a new proposal
(define-public (submit-proposal 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (proposal-type (string-ascii 20))
  (funding-amount uint)
)
  (let (
    (sender tx-sender)
    (current-height block-height)
    (proposal-id (+ (var-get proposal-counter) u1))
    (member-info (unwrap! (map-get? members { member: sender }) err-not-member))
  )
    (asserts! (not (var-get contract-paused)) err-execution-failed)
    (asserts! (get is-active member-info) err-not-member)
    (asserts! (>= (get stake member-info) min-proposal-stake) err-insufficient-stake)
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        proposer: sender,
        title: title,
        description: description,
        start-height: current-height,
        end-height: (+ current-height voting-period),
        yes-votes: u0,
        no-votes: u0,
        total-votes: u0,
        executed: false,
        proposal-type: proposal-type,
        funding-amount: funding-amount,
        status: "active"
      }
    )
    
    ;; Update counter
    (var-set proposal-counter proposal-id)
    
    (ok proposal-id)
  )
)

;; Cast vote on a proposal
(define-public (cast-vote (proposal-id uint) (vote bool))
  (let (
    (sender tx-sender)
    (current-height block-height)
    (proposal-info (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
    (member-info (unwrap! (map-get? members { member: sender }) err-not-member))
    (voting-power (get voting-power member-info))
  )
    (asserts! (not (var-get contract-paused)) err-execution-failed)
    (asserts! (get is-active member-info) err-not-member)
    (asserts! (is-eq (get status proposal-info) "active") err-proposal-not-active)
    (asserts! (<= current-height (get end-height proposal-info)) err-proposal-expired)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: sender })) err-already-voted)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: sender }
      {
        vote: vote,
        voting-power: voting-power,
        block-height: current-height
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal-info
        {
          yes-votes: (if vote (+ (get yes-votes proposal-info) voting-power) (get yes-votes proposal-info)),
          no-votes: (if vote (get no-votes proposal-info) (+ (get no-votes proposal-info) voting-power)),
          total-votes: (+ (get total-votes proposal-info) voting-power)
        }
      )
    )
    
    (ok true)
  )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal-info (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
    (current-height block-height)
    (total-voting-power (var-get total-staked))
    (quorum-met (>= (* (get total-votes proposal-info) u10000) 
                   (* total-voting-power quorum-threshold)))
    (proposal-passed (> (get yes-votes proposal-info) (get no-votes proposal-info)))
  )
    (asserts! (not (var-get contract-paused)) err-execution-failed)
    (asserts! (> current-height (get end-height proposal-info)) err-proposal-not-active)
    (asserts! (not (get executed proposal-info)) err-execution-failed)
    (asserts! quorum-met err-invalid-quorum)
    (asserts! proposal-passed err-proposal-failed)
    
    ;; Mark as executed
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal-info { executed: true, status: "executed" })
    )
    
    ;; Handle funding if requested
    (if (> (get funding-amount proposal-info) u0)
      (begin
        (map-set treasury-allocations
          { proposal-id: proposal-id }
          {
            amount: (get funding-amount proposal-info),
            recipient: (get proposer proposal-info),
            released: false
          }
        )
        (ok true)
      )
      (ok true)
    )
  )
)

;; Delegate voting power to another member
(define-public (delegate-voting-power (delegatee principal))
  (let (
    (sender tx-sender)
    (member-info (unwrap! (map-get? members { member: sender }) err-not-member))
    (delegatee-info (unwrap! (map-get? members { member: delegatee }) err-not-member))
    (voting-power (get voting-power member-info))
  )
    (asserts! (not (var-get contract-paused)) err-execution-failed)
    (asserts! (get is-active member-info) err-not-member)
    (asserts! (get is-active delegatee-info) err-not-member)
    (asserts! (not (is-eq sender delegatee)) err-invalid-voting-power)
    
    ;; Update delegation
    (map-set members
      { member: sender }
      (merge member-info { delegated-to: (some delegatee), voting-power: u0 })
    )
    
    (map-set members
      { member: delegatee }
      (merge delegatee-info { voting-power: (+ (get voting-power delegatee-info) voting-power) })
    )
    
    (map-set delegations
      { delegator: sender, delegatee: delegatee }
      { voting-power: voting-power, active: true }
    )
    
    (ok true)
  )
)

;; Emergency pause function (owner only)
(define-public (emergency-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Read-only functions

;; Get member information
(define-read-only (get-member-info (member principal))
  (map-get? members { member: member })
)

;; Get proposal information
(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get vote information
(define-read-only (get-vote-info (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get governance stats
(define-read-only (get-governance-stats)
  {
    total-members: (var-get total-members),
    total-staked: (var-get total-staked),
    total-proposals: (var-get proposal-counter),
    contract-paused: (var-get contract-paused),
    treasury-balance: (var-get treasury-balance)
  }
)

;; Check if proposal has met quorum
(define-read-only (check-quorum (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-info
    (let (
      (total-voting-power (var-get total-staked))
      (proposal-votes (get total-votes proposal-info))
    )
      (>= (* proposal-votes u10000) (* total-voting-power quorum-threshold))
    )
    false
  )
)

;; Get proposal status
(define-read-only (get-proposal-status (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-info
    (let (
      (current-height block-height)
      (end-height (get end-height proposal-info))
      (quorum-met (check-quorum proposal-id))
      (proposal-passed (> (get yes-votes proposal-info) (get no-votes proposal-info)))
    )
      (if (get executed proposal-info)
        "executed"
        (if (> current-height end-height)
          (if (and quorum-met proposal-passed)
            "passed"
            "failed"
          )
          "active"
        )
      )
    )
    "not-found"
  )
)

;; Private functions

;; Calculate voting power decay (unused in this implementation but included for future use)
(define-private (calculate-voting-power-decay (member-stake uint) (registration-height uint))
  (let (
    (blocks-since-registration (- block-height registration-height))
    (decay-factor (if (> blocks-since-registration u52560) ;; ~1 year in blocks
                     u9000  ;; 90% of original power
                     u10000 ;; 100% of original power
                 ))
  )
    (/ (* member-stake decay-factor) u10000)
  )
)
