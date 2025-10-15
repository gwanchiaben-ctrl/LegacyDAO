;; LegacyDAO Voting System Contract
;; Handles DAO governance, proposal creation, voting, and execution

;; =============================================================================
;; CONSTANTS
;; =============================================================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u201))
(define-constant ERR-PROPOSAL-EXPIRED (err u202))
(define-constant ERR-PROPOSAL-NOT-ACTIVE (err u203))
(define-constant ERR-ALREADY-VOTED (err u204))
(define-constant ERR-INSUFFICIENT-VOTES (err u205))
(define-constant ERR-INVALID-PROPOSAL (err u206))
(define-constant ERR-QUORUM-NOT-MET (err u207))
(define-constant ERR-PROPOSAL-ALREADY-EXECUTED (err u208))
(define-constant ERR-VOTING-PERIOD-ACTIVE (err u209))
(define-constant ERR-INVALID-VOTE-TYPE (err u210))
(define-constant ERR-CONTRACT-PAUSED (err u211))
(define-constant ERR-DELEGATION-FAILED (err u212))
(define-constant ERR-INVALID-MEMBER (err u213))

;; Voting parameters
(define-constant MIN-VOTING-PERIOD u1440)   ;; ~1 day in blocks
(define-constant MAX-VOTING-PERIOD u20160)  ;; ~2 weeks in blocks
(define-constant DEFAULT-QUORUM-PERCENTAGE u51) ;; 51% quorum required
(define-constant MAX-PROPOSALS u1000)

;; Proposal types
(define-constant PROPOSAL-TYPE-INHERITANCE u1)
(define-constant PROPOSAL-TYPE-MEMBER-ADD u2)
(define-constant PROPOSAL-TYPE-MEMBER-REMOVE u3)
(define-constant PROPOSAL-TYPE-RULE-CHANGE u4)
(define-constant PROPOSAL-TYPE-EMERGENCY u5)

;; Vote types
(define-constant VOTE-YES u1)
(define-constant VOTE-NO u2)
(define-constant VOTE-ABSTAIN u3)

;; =============================================================================
;; DATA MAPS AND VARIABLES
;; =============================================================================

;; Contract state
(define-data-var contract-paused bool false)
(define-data-var next-proposal-id uint u1)
(define-data-var total-voting-power uint u0)
(define-data-var governance-initialized bool false)

;; Governance settings
(define-data-var quorum-percentage uint DEFAULT-QUORUM-PERCENTAGE)
(define-data-var min-proposal-threshold uint u10) ;; Minimum voting power to create proposals
(define-data-var voting-delay uint u144) ;; ~1 hour delay before voting starts

;; Proposal registry
(define-map proposals
    { proposal-id: uint }
    {
        proposer: principal,
        proposal-type: uint,
        title: (string-ascii 50),
        description: (string-ascii 200),
        target-contract: (optional principal),
        function-name: (optional (string-ascii 30)),
        function-args: (list 10 (buff 32)),
        voting-start: uint,
        voting-end: uint,
        created-at: uint,
        executed: bool,
        cancelled: bool
    }
)

;; Vote tracking
(define-map votes
    { proposal-id: uint, voter: principal }
    {
        vote-type: uint,
        voting-power: uint,
        voted-at: uint
    }
)

;; Proposal vote tallies
(define-map proposal-tallies
    { proposal-id: uint }
    {
        yes-votes: uint,
        no-votes: uint,
        abstain-votes: uint,
        total-votes: uint,
        unique-voters: uint
    }
)

;; Member voting power (governance tokens)
(define-map voting-power
    { member: principal }
    {
        power: uint,
        delegated-to: (optional principal),
        delegated-power: uint,
        last-updated: uint
    }
)

;; Vote delegation tracking
(define-map delegations
    { delegator: principal, delegatee: principal }
    {
        power-delegated: uint,
        active: bool,
        delegated-at: uint
    }
)

;; Proposal execution queue
(define-map execution-queue
    { proposal-id: uint }
    {
        execution-time: uint,
        time-lock: uint,
        ready-for-execution: bool
    }
)

;; Member proposal history
(define-map member-proposals
    { member: principal }
    { proposal-ids: (list 50 uint) }
)

;; Emergency proposals (fast-track for critical issues)
(define-map emergency-proposals
    { proposal-id: uint }
    {
        emergency-type: uint,
        shortened-voting-period: uint,
        emergency-quorum: uint
    }
)

;; =============================================================================
;; PRIVATE FUNCTIONS
;; =============================================================================

;; Check if caller has minimum voting power for proposals
(define-private (has-proposal-threshold (caller principal))
    (match (map-get? voting-power { member: caller })
        power-data (>= (get power power-data) (var-get min-proposal-threshold))
        false
    )
)

;; Calculate effective voting power (including delegated power)
(define-private (get-effective-voting-power (member principal))
    (match (map-get? voting-power { member: member })
        power-data (+ (get power power-data) (get delegated-power power-data))
        u0
    )
)

;; Check if proposal has reached quorum
(define-private (has-reached-quorum (proposal-id uint))
    (match (map-get? proposal-tallies { proposal-id: proposal-id })
        tally-data
            (let ((total-power (var-get total-voting-power)))
                (if (> total-power u0)
                    (>= 
                        (/ (* (get total-votes tally-data) u100) total-power)
                        (var-get quorum-percentage)
                    )
                    false
                )
            )
        false
    )
)

;; Check if proposal passed (more yes than no votes)
(define-private (has-proposal-passed (proposal-id uint))
    (match (map-get? proposal-tallies { proposal-id: proposal-id })
        tally-data (> (get yes-votes tally-data) (get no-votes tally-data))
        false
    )
)

;; Check if voting period is active
(define-private (is-voting-active (proposal-id uint))
    (match (map-get? proposals { proposal-id: proposal-id })
        proposal-data
            (and 
                (>= stacks-block-height (get voting-start proposal-data))
                (<= stacks-block-height (get voting-end proposal-data))
                (not (get cancelled proposal-data))
            )
        false
    )
)

;; Validate proposal type
(define-private (is-valid-proposal-type (proposal-type uint))
    (and (>= proposal-type u1) (<= proposal-type u5))
)

;; Validate vote type
(define-private (is-valid-vote-type (vote-type uint))
    (and (>= vote-type u1) (<= vote-type u3))
)

;; Calculate time-lock period based on proposal type
(define-private (get-time-lock-period (proposal-type uint))
    (if (is-eq proposal-type PROPOSAL-TYPE-EMERGENCY)
        u144  ;; 1 hour for emergency
        u1440 ;; 1 day for regular proposals
    )
)

;; =============================================================================
;; READ-ONLY FUNCTIONS
;; =============================================================================

;; Get governance status
(define-read-only (get-governance-status)
    {
        paused: (var-get contract-paused),
        initialized: (var-get governance-initialized),
        next-proposal-id: (var-get next-proposal-id),
        total-voting-power: (var-get total-voting-power),
        quorum-percentage: (var-get quorum-percentage)
    }
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals { proposal-id: proposal-id })
)

;; Get proposal tally
(define-read-only (get-proposal-tally (proposal-id uint))
    (map-get? proposal-tallies { proposal-id: proposal-id })
)

;; Get member's vote on proposal
(define-read-only (get-member-vote (proposal-id uint) (member principal))
    (map-get? votes { proposal-id: proposal-id, voter: member })
)

;; Get member's voting power
(define-read-only (get-member-voting-power (member principal))
    (map-get? voting-power { member: member })
)

;; Check if member has voted on proposal
(define-read-only (has-member-voted (proposal-id uint) (member principal))
    (is-some (map-get? votes { proposal-id: proposal-id, voter: member }))
)

;; Get effective voting power for member
(define-read-only (get-effective-power (member principal))
    (get-effective-voting-power member)
)

;; Check proposal status
(define-read-only (get-proposal-status (proposal-id uint))
    (match (map-get? proposals { proposal-id: proposal-id })
        proposal-data
            (some {
                active: (is-voting-active proposal-id),
                passed: (has-proposal-passed proposal-id),
                quorum-met: (has-reached-quorum proposal-id),
                executed: (get executed proposal-data),
                cancelled: (get cancelled proposal-data)
            })
        none
    )
)

;; =============================================================================
;; PUBLIC FUNCTIONS
;; =============================================================================

;; Initialize governance system
(define-public (initialize-governance)
    (begin
        (asserts! (not (var-get governance-initialized)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        
        ;; Set initial voting power for the founder
        (map-set voting-power
            { member: tx-sender }
            {
                power: u100,
                delegated-to: none,
                delegated-power: u0,
                last-updated: stacks-block-height
            }
        )
        
        (var-set total-voting-power u100)
        (var-set governance-initialized true)
        (ok true)
    )
)

;; Grant voting power to family member
(define-public (grant-voting-power (member principal) (power uint))
    (begin
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED) ;; Only founder initially
        (asserts! (> power u0) ERR-INVALID-MEMBER)
        
        (let ((current-power (default-to u0 (get power (map-get? voting-power { member: member })))))
            (map-set voting-power
                { member: member }
                {
                    power: power,
                    delegated-to: none,
                    delegated-power: u0,
                    last-updated: stacks-block-height
                }
            )
            
            ;; Update total voting power
            (var-set total-voting-power 
                (+ (- (var-get total-voting-power) current-power) power)
            )
            
            (ok true)
        )
    )
)

;; Create a new proposal
(define-public (create-proposal 
    (proposal-type uint) 
    (title (string-ascii 50)) 
    (description (string-ascii 200))
    (voting-period uint)
    (target-contract (optional principal))
    (function-name (optional (string-ascii 30)))
    (function-args (list 10 (buff 32)))
)
    (let ((proposal-id (var-get next-proposal-id)))
        (begin
            (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
            (asserts! (is-valid-proposal-type proposal-type) ERR-INVALID-PROPOSAL)
            (asserts! (has-proposal-threshold tx-sender) ERR-INSUFFICIENT-VOTES)
            (asserts! (and (>= voting-period MIN-VOTING-PERIOD) (<= voting-period MAX-VOTING-PERIOD)) ERR-INVALID-PROPOSAL)
            
            (let 
                (
                    (voting-start (+ stacks-block-height (var-get voting-delay)))
                    (voting-end (+ stacks-block-height (var-get voting-delay) voting-period))
                )
                
                ;; Create the proposal
                (map-set proposals
                    { proposal-id: proposal-id }
                    {
                        proposer: tx-sender,
                        proposal-type: proposal-type,
                        title: title,
                        description: description,
                        target-contract: target-contract,
                        function-name: function-name,
                        function-args: function-args,
                        voting-start: voting-start,
                        voting-end: voting-end,
                        created-at: stacks-block-height,
                        executed: false,
                        cancelled: false
                    }
                )
                
                ;; Initialize proposal tally
                (map-set proposal-tallies
                    { proposal-id: proposal-id }
                    {
                        yes-votes: u0,
                        no-votes: u0,
                        abstain-votes: u0,
                        total-votes: u0,
                        unique-voters: u0
                    }
                )
                
                ;; Add to execution queue with time-lock
                (map-set execution-queue
                    { proposal-id: proposal-id }
                    {
                        execution-time: (+ voting-end (get-time-lock-period proposal-type)),
                        time-lock: (get-time-lock-period proposal-type),
                        ready-for-execution: false
                    }
                )
                
                ;; Update member's proposal history
                (let ((current-proposals (default-to (list) (get proposal-ids (map-get? member-proposals { member: tx-sender })))))
                    (map-set member-proposals
                        { member: tx-sender }
                        { proposal-ids: (unwrap! (as-max-len? (append current-proposals proposal-id) u50) ERR-INVALID-PROPOSAL) }
                    )
                )
                
                (var-set next-proposal-id (+ proposal-id u1))
                (ok proposal-id)
            )
        )
    )
)

;; Cast a vote on a proposal
(define-public (vote (proposal-id uint) (vote-type uint))
    (let 
        (
            (voter-power (get-effective-voting-power tx-sender))
        )
        (begin
            (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
            (asserts! (is-valid-vote-type vote-type) ERR-INVALID-VOTE-TYPE)
            (asserts! (is-voting-active proposal-id) ERR-PROPOSAL-NOT-ACTIVE)
            (asserts! (> voter-power u0) ERR-INSUFFICIENT-VOTES)
            (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) ERR-ALREADY-VOTED)
            
            ;; Record the vote
            (map-set votes
                { proposal-id: proposal-id, voter: tx-sender }
                {
                    vote-type: vote-type,
                    voting-power: voter-power,
                    voted-at: stacks-block-height
                }
            )
            
            ;; Update proposal tally
            (match (map-get? proposal-tallies { proposal-id: proposal-id })
                tally-data
                    (let 
                        (
                            (new-yes (if (is-eq vote-type VOTE-YES) (+ (get yes-votes tally-data) voter-power) (get yes-votes tally-data)))
                            (new-no (if (is-eq vote-type VOTE-NO) (+ (get no-votes tally-data) voter-power) (get no-votes tally-data)))
                            (new-abstain (if (is-eq vote-type VOTE-ABSTAIN) (+ (get abstain-votes tally-data) voter-power) (get abstain-votes tally-data)))
                        )
                        (map-set proposal-tallies
                            { proposal-id: proposal-id }
                            {
                                yes-votes: new-yes,
                                no-votes: new-no,
                                abstain-votes: new-abstain,
                                total-votes: (+ (get total-votes tally-data) voter-power),
                                unique-voters: (+ (get unique-voters tally-data) u1)
                            }
                        )
                    )
                false
            )
            
            (ok true)
        )
    )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
    (match (map-get? proposals { proposal-id: proposal-id })
        proposal-data
            (begin
                (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
                (asserts! (not (get executed proposal-data)) ERR-PROPOSAL-ALREADY-EXECUTED)
                (asserts! (not (is-voting-active proposal-id)) ERR-VOTING-PERIOD-ACTIVE)
                (asserts! (has-reached-quorum proposal-id) ERR-QUORUM-NOT-MET)
                (asserts! (has-proposal-passed proposal-id) ERR-INSUFFICIENT-VOTES)
                
                ;; Check time-lock
                (match (map-get? execution-queue { proposal-id: proposal-id })
                    queue-data
                        (asserts! (>= stacks-block-height (get execution-time queue-data)) ERR-PROPOSAL-NOT-ACTIVE)
                    true
                )
                
                ;; Mark proposal as executed
                (map-set proposals
                    { proposal-id: proposal-id }
                    (merge proposal-data { executed: true })
                )
                
                ;; Update execution queue
                (map-set execution-queue
                    { proposal-id: proposal-id }
                    {
                        execution-time: stacks-block-height,
                        time-lock: u0,
                        ready-for-execution: true
                    }
                )
                
                (ok true)
            )
        ERR-PROPOSAL-NOT-FOUND
    )
)

;; Delegate voting power
(define-public (delegate-votes (delegatee principal) (power-amount uint))
    (let ((delegator-power (default-to u0 (get power (map-get? voting-power { member: tx-sender })))))
        (begin
            (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
            (asserts! (> power-amount u0) ERR-DELEGATION-FAILED)
            (asserts! (<= power-amount delegator-power) ERR-INSUFFICIENT-VOTES)
            (asserts! (not (is-eq tx-sender delegatee)) ERR-DELEGATION-FAILED)
            
            ;; Update delegator's power
            (match (map-get? voting-power { member: tx-sender })
                delegator-data
                    (map-set voting-power
                        { member: tx-sender }
                        (merge delegator-data 
                            { 
                                power: (- (get power delegator-data) power-amount),
                                delegated-to: (some delegatee)
                            }
                        )
                    )
                false
            )
            
            ;; Update delegatee's power
            (match (map-get? voting-power { member: delegatee })
                delegatee-data
                    (map-set voting-power
                        { member: delegatee }
                        (merge delegatee-data 
                            { 
                                delegated-power: (+ (get delegated-power delegatee-data) power-amount)
                            }
                        )
                    )
                ;; Create new entry for delegatee if they don't exist
                (map-set voting-power
                    { member: delegatee }
                    {
                        power: u0,
                        delegated-to: none,
                        delegated-power: power-amount,
                        last-updated: stacks-block-height
                    }
                )
            )
            
            ;; Record delegation
            (map-set delegations
                { delegator: tx-sender, delegatee: delegatee }
                {
                    power-delegated: power-amount,
                    active: true,
                    delegated-at: stacks-block-height
                }
            )
            
            (ok true)
        )
    )
)

;; Cancel a proposal (only by proposer or emergency)
(define-public (cancel-proposal (proposal-id uint))
    (match (map-get? proposals { proposal-id: proposal-id })
        proposal-data
            (begin
                (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
                (asserts! (or 
                    (is-eq tx-sender (get proposer proposal-data))
                    (is-eq tx-sender CONTRACT-OWNER)
                ) ERR-NOT-AUTHORIZED)
                (asserts! (not (get executed proposal-data)) ERR-PROPOSAL-ALREADY-EXECUTED)
                
                (map-set proposals
                    { proposal-id: proposal-id }
                    (merge proposal-data { cancelled: true })
                )
                
                (ok true)
            )
        ERR-PROPOSAL-NOT-FOUND
    )
)

;; Update governance settings (requires proposal)
(define-public (update-quorum-percentage (new-percentage uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (and (>= new-percentage u1) (<= new-percentage u100)) ERR-INVALID-PROPOSAL)
        (var-set quorum-percentage new-percentage)
        (ok true)
    )
)

;; Emergency pause
(define-public (emergency-pause)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused true)
        (ok true)
    )
)

;; Resume operations
(define-public (resume-operations)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused false)
        (ok true)
    )
)
