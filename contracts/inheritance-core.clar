;; LegacyDAO Inheritance Core Contract
;; Handles family member registration, asset management, and inheritance distribution

;; =============================================================================
;; CONSTANTS
;; =============================================================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-MEMBER (err u101))
(define-constant ERR-MEMBER-EXISTS (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-INVALID-BENEFICIARY (err u104))
(define-constant ERR-INHERITANCE-NOT-ACTIVE (err u105))
(define-constant ERR-ALREADY-DISTRIBUTED (err u106))
(define-constant ERR-INVALID-PERCENTAGE (err u107))
(define-constant ERR-CONTRACT-PAUSED (err u108))
(define-constant ERR-INVALID-ASSET (err u109))
(define-constant ERR-TIME-NOT-REACHED (err u110))

(define-constant MAX-FAMILY-MEMBERS u50)
(define-constant MAX-BENEFICIARIES u20)
(define-constant MIN-DISTRIBUTION-DELAY u52560) ;; ~1 year in blocks

;; =============================================================================
;; DATA MAPS AND VARIABLES
;; =============================================================================

;; Contract state
(define-data-var contract-paused bool false)
(define-data-var total-assets uint u0)
(define-data-var dao-initialized bool false)
(define-data-var next-asset-id uint u1)

;; Family member roles
(define-constant ROLE-FOUNDER u1)
(define-constant ROLE-HEIR u2)
(define-constant ROLE-BENEFICIARY u3)
(define-constant ROLE-GUARDIAN u4)

;; Family members registry
(define-map family-members
    { member: principal }
    {
        role: uint,
        joined-at: uint,
        voting-weight: uint,
        active: bool,
        contributions: uint
    }
)

;; Asset registry
(define-map assets
    { asset-id: uint }
    {
        owner: principal,
        asset-type: (string-ascii 20),
        value: uint,
        locked: bool,
        created-at: uint,
        description: (string-ascii 100)
    }
)

;; Inheritance rules
(define-map inheritance-rules
    { rule-id: uint }
    {
        creator: principal,
        trigger-condition: uint, ;; 1=time, 2=event, 3=vote
        trigger-value: uint,
        distribution-type: uint, ;; 1=equal, 2=weighted, 3=custom
        active: bool,
        created-at: uint
    }
)

;; Beneficiary allocations
(define-map beneficiary-allocations
    { beneficiary: principal, rule-id: uint }
    {
        percentage: uint,
        asset-types: (list 5 (string-ascii 20)),
        conditions-met: bool,
        distributed: bool
    }
)

;; Distribution records
(define-map distribution-history
    { distribution-id: uint }
    {
        recipient: principal,
        asset-id: uint,
        amount: uint,
        distributed-at: uint,
        rule-id: uint
    }
)

;; Asset ownership tracking
(define-map owner-assets
    { owner: principal }
    { asset-ids: (list 50 uint) }
)

;; Emergency contacts
(define-map emergency-contacts
    { member: principal }
    {
        contact: principal,
        relationship: (string-ascii 20),
        authorized: bool
    }
)

;; =============================================================================
;; PRIVATE FUNCTIONS
;; =============================================================================

;; Check if caller is authorized family member
(define-private (is-authorized-member (caller principal))
    (match (map-get? family-members { member: caller })
        member-data (get active member-data)
        false
    )
)

;; Check if caller has specific role
(define-private (has-role (caller principal) (required-role uint))
    (match (map-get? family-members { member: caller })
        member-data (and 
            (get active member-data)
            (>= (get role member-data) required-role)
        )
        false
    )
)

;; Validate percentage (must be between 0 and 100)
(define-private (is-valid-percentage (percentage uint))
    (and (>= percentage u0) (<= percentage u100))
)

;; Calculate weighted distribution amount
(define-private (calculate-distribution-amount (total-value uint) (percentage uint))
    (/ (* total-value percentage) u100)
)

;; Check if distribution conditions are met
(define-private (check-distribution-conditions (rule-id uint))
    (match (map-get? inheritance-rules { rule-id: rule-id })
        rule-data
            (if (is-eq (get trigger-condition rule-data) u1) ;; time-based
                (>= stacks-block-height (get trigger-value rule-data))
                true ;; For now, assume other conditions are met
            )
        false
    )
)

;; Get total family member count
(define-private (get-family-member-count)
    (fold count-active-members (list 
        CONTRACT-OWNER ;; Add more principals as needed for counting
    ) u0)
)

;; Helper function for counting active members
(define-private (count-active-members (member principal) (count uint))
    (if (is-authorized-member member)
        (+ count u1)
        count
    )
)

;; =============================================================================
;; READ-ONLY FUNCTIONS
;; =============================================================================

;; Get contract status
(define-read-only (get-contract-status)
    {
        paused: (var-get contract-paused),
        initialized: (var-get dao-initialized),
        total-assets: (var-get total-assets),
        next-asset-id: (var-get next-asset-id)
    }
)

;; Get family member info
(define-read-only (get-family-member (member principal))
    (map-get? family-members { member: member })
)

;; Get asset info
(define-read-only (get-asset (asset-id uint))
    (map-get? assets { asset-id: asset-id })
)

;; Get inheritance rule
(define-read-only (get-inheritance-rule (rule-id uint))
    (map-get? inheritance-rules { rule-id: rule-id })
)

;; Get beneficiary allocation
(define-read-only (get-beneficiary-allocation (beneficiary principal) (rule-id uint))
    (map-get? beneficiary-allocations { beneficiary: beneficiary, rule-id: rule-id })
)

;; Check if member is authorized
(define-read-only (is-member-authorized (member principal))
    (is-authorized-member member)
)

;; =============================================================================
;; PUBLIC FUNCTIONS
;; =============================================================================

;; Initialize the DAO (can only be called once)
(define-public (initialize-dao)
    (begin
        (asserts! (not (var-get dao-initialized)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        
        ;; Register the founder
        (map-set family-members 
            { member: tx-sender }
            {
                role: ROLE-FOUNDER,
                joined-at: stacks-block-height,
                voting-weight: u100,
                active: true,
                contributions: u0
            }
        )
        
        (var-set dao-initialized true)
        (ok true)
    )
)

;; Register a new family member
(define-public (register-family-member (new-member principal) (role uint) (voting-weight uint))
    (begin
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        (asserts! (is-none (map-get? family-members { member: new-member })) ERR-MEMBER-EXISTS)
        (asserts! (and (>= role u1) (<= role u4)) ERR-INVALID-MEMBER)
        (asserts! (and (>= voting-weight u1) (<= voting-weight u100)) ERR-INVALID-PERCENTAGE)
        
        (map-set family-members 
            { member: new-member }
            {
                role: role,
                joined-at: stacks-block-height,
                voting-weight: voting-weight,
                active: true,
                contributions: u0
            }
        )
        
        (ok true)
    )
)

;; Add assets to the inheritance pool
(define-public (add-asset (asset-type (string-ascii 20)) (value uint) (description (string-ascii 100)))
    (let ((asset-id (var-get next-asset-id)))
        (begin
            (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
            (asserts! (is-authorized-member tx-sender) ERR-NOT-AUTHORIZED)
            (asserts! (> value u0) ERR-INVALID-ASSET)
            
            ;; Create the asset
            (map-set assets
                { asset-id: asset-id }
                {
                    owner: tx-sender,
                    asset-type: asset-type,
                    value: value,
                    locked: false,
                    created-at: stacks-block-height,
                    description: description
                }
            )
            
            ;; Update owner's asset list
            (let ((current-assets (default-to (list) (get asset-ids (map-get? owner-assets { owner: tx-sender })))))
                (map-set owner-assets
                    { owner: tx-sender }
                    { asset-ids: (unwrap! (as-max-len? (append current-assets asset-id) u50) ERR-INVALID-ASSET) }
                )
            )
            
            ;; Update counters
            (var-set next-asset-id (+ asset-id u1))
            (var-set total-assets (+ (var-get total-assets) value))
            
            ;; Update member contributions
            (match (map-get? family-members { member: tx-sender })
                member-data
                    (map-set family-members
                        { member: tx-sender }
                        (merge member-data { contributions: (+ (get contributions member-data) value) })
                    )
                false
            )
            
            (ok asset-id)
        )
    )
)

;; Create inheritance rule
(define-public (create-inheritance-rule (rule-id uint) (trigger-condition uint) (trigger-value uint) (distribution-type uint))
    (begin
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        (asserts! (is-none (map-get? inheritance-rules { rule-id: rule-id })) ERR-INVALID-BENEFICIARY)
        (asserts! (and (>= trigger-condition u1) (<= trigger-condition u3)) ERR-INVALID-BENEFICIARY)
        (asserts! (and (>= distribution-type u1) (<= distribution-type u3)) ERR-INVALID-BENEFICIARY)
        
        (map-set inheritance-rules
            { rule-id: rule-id }
            {
                creator: tx-sender,
                trigger-condition: trigger-condition,
                trigger-value: trigger-value,
                distribution-type: distribution-type,
                active: true,
                created-at: stacks-block-height
            }
        )
        
        (ok true)
    )
)

;; Set beneficiary allocation
(define-public (set-beneficiary-allocation (beneficiary principal) (rule-id uint) (percentage uint) (asset-types (list 5 (string-ascii 20))))
    (begin
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        (asserts! (is-valid-percentage percentage) ERR-INVALID-PERCENTAGE)
        (asserts! (is-some (map-get? inheritance-rules { rule-id: rule-id })) ERR-INVALID-BENEFICIARY)
        
        (map-set beneficiary-allocations
            { beneficiary: beneficiary, rule-id: rule-id }
            {
                percentage: percentage,
                asset-types: asset-types,
                conditions-met: false,
                distributed: false
            }
        )
        
        (ok true)
    )
)

;; Trigger asset distribution
(define-public (trigger-distribution (rule-id uint) (asset-id uint))
    (let 
        (
            (asset-data (unwrap! (map-get? assets { asset-id: asset-id }) ERR-INVALID-ASSET))
            (rule-data (unwrap! (map-get? inheritance-rules { rule-id: rule-id }) ERR-INVALID-BENEFICIARY))
        )
        (begin
            (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
            (asserts! (is-authorized-member tx-sender) ERR-NOT-AUTHORIZED)
            (asserts! (get active rule-data) ERR-INHERITANCE-NOT-ACTIVE)
            (asserts! (check-distribution-conditions rule-id) ERR-TIME-NOT-REACHED)
            (asserts! (not (get locked asset-data)) ERR-INVALID-ASSET)
            
            ;; Lock the asset during distribution
            (map-set assets
                { asset-id: asset-id }
                (merge asset-data { locked: true })
            )
            
            (ok true)
        )
    )
)

;; Emergency pause contract
(define-public (emergency-pause)
    (begin
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused true)
        (ok true)
    )
)

;; Resume contract operations
(define-public (resume-operations)
    (begin
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused false)
        (ok true)
    )
)

;; Update member status
(define-public (update-member-status (member principal) (active bool))
    (begin
        (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
        (asserts! (has-role tx-sender ROLE-FOUNDER) ERR-NOT-AUTHORIZED)
        
        (match (map-get? family-members { member: member })
            member-data
                (begin
                    (map-set family-members
                        { member: member }
                        (merge member-data { active: active })
                    )
                    (ok true)
                )
            ERR-INVALID-MEMBER
        )
    )
)
