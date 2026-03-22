;; DeedLink - On-chain Property Title Registry
;; Ownership transfers, lien records, and title insurance anchored to Bitcoin finality
;; Built for the Stacks blockchain (Clarity 2+)

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-PROPERTY-NOT-FOUND      (err u101))
(define-constant ERR-PROPERTY-EXISTS         (err u102))
(define-constant ERR-INVALID-PRICE           (err u103))
(define-constant ERR-NOT-OWNER               (err u104))
(define-constant ERR-LIEN-NOT-FOUND          (err u105))
(define-constant ERR-LIEN-EXISTS             (err u106))
(define-constant ERR-LIEN-ACTIVE             (err u107))
(define-constant ERR-INSURANCE-NOT-FOUND     (err u108))
(define-constant ERR-INSURANCE-EXISTS        (err u109))
(define-constant ERR-INSURANCE-EXPIRED       (err u110))
(define-constant ERR-TRANSFER-PENDING        (err u111))
(define-constant ERR-NO-TRANSFER-PENDING     (err u112))
(define-constant ERR-NOT-BUYER               (err u113))
(define-constant ERR-INSUFFICIENT-FUNDS      (err u114))
(define-constant ERR-INVALID-PARAM           (err u115))
(define-constant ERR-REGISTRAR-NOT-FOUND     (err u116))
(define-constant ERR-ALREADY-REGISTRAR       (err u117))
(define-constant ERR-PROPERTY-ENCUMBERED     (err u118))
(define-constant ERR-CLAIM-NOT-FOUND         (err u119))
(define-constant ERR-CLAIM-RESOLVED          (err u120))

;; Insurance premium rate: 0.5% of property value (in basis points: 50 / 10000)
(define-constant INSURANCE-PREMIUM-BPS u50)
(define-constant BASIS-POINTS-DENOM u10000)

;; Insurance coverage duration in Stacks blocks (~1 year at ~10 min/block)
(define-constant INSURANCE-DURATION-BLOCKS u52560)

;; Minimum blocks to wait for Bitcoin finality confirmation before transfer settles
(define-constant BTC-FINALITY-BLOCKS u6)

;; Maximum lien amount sanity check (1 billion STX in micro-STX)
(define-constant MAX-LIEN-AMOUNT u1000000000000000)

;; ============================================================
;; DATA VARS
;; ============================================================

;; Total properties ever registered
(define-data-var total-properties uint u0)

;; Total liens ever recorded
(define-data-var total-liens uint u0)

;; Total insurance policies ever issued
(define-data-var total-policies uint u0)

;; Total insurance claims ever filed
(define-data-var total-claims uint u0)

;; Treasury balance (insurance premiums collected)
(define-data-var treasury-balance uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Approved registrars who can register new properties on behalf of owners
(define-map registrars
  { registrar: principal }
  { active: bool, added-at: uint, added-by: principal }
)

;; Core property record
;; property-id: unique identifier (incrementing uint)
(define-map properties
  { property-id: uint }
  {
    parcel-id:         (string-ascii 64),   ;; legal parcel / APN identifier
    legal-description: (string-ascii 256),  ;; legal description of the property
    owner:             principal,
    registered-at:     uint,                ;; stacks-block-height at registration
    last-transfer-at:  uint,                ;; stacks-block-height of last ownership change
    appraised-value:   uint,                ;; value in micro-STX
    active:            bool                 ;; false if property is de-listed / archived
  }
)

;; Reverse lookup: parcel-id string -> property-id
(define-map parcel-to-id
  { parcel-id: (string-ascii 64) }
  { property-id: uint }
)

;; Pending ownership transfer (escrow-style two-step handoff)
(define-map pending-transfers
  { property-id: uint }
  {
    seller:           principal,
    buyer:            principal,
    agreed-price:     uint,               ;; micro-STX
    initiated-at:     uint,               ;; stacks-block-height
    btc-anchor-block: uint,               ;; Bitcoin block height at initiation (informational)
    finality-block:   uint,               ;; stacks-block-height after which buyer can accept
    escrow-held:      uint                ;; micro-STX currently held in escrow by contract
  }
)

;; Lien record
;; A lien is a financial claim against a property (mortgage, tax, mechanic, judgment, etc.)
(define-map liens
  { lien-id: uint }
  {
    property-id:  uint,
    lienholder:   principal,
    lien-type:    (string-ascii 32),   ;; "mortgage" | "tax" | "mechanics" | "judgment" | "other"
    amount:       uint,                ;; micro-STX
    recorded-at:  uint,               ;; stacks-block-height
    released-at:  uint,               ;; 0 = still active
    notes:        (string-ascii 128)
  }
)

;; Index: property-id -> list of lien-ids (up to 20 liens per property)
(define-map property-liens
  { property-id: uint }
  { lien-ids: (list 20 uint) }
)

;; Title insurance policy
(define-map insurance-policies
  { policy-id: uint }
  {
    property-id:     uint,
    insured:         principal,           ;; property owner at time of issuance
    coverage-amount: uint,               ;; micro-STX
    premium-paid:    uint,               ;; micro-STX
    issued-at:       uint,               ;; stacks-block-height
    expires-at:      uint,               ;; stacks-block-height
    active:          bool
  }
)

;; Index: property-id -> active policy-id (u0 = none)
(define-map property-policy
  { property-id: uint }
  { policy-id: uint }
)

;; Insurance claim
(define-map insurance-claims
  { claim-id: uint }
  {
    policy-id:    uint,
    property-id:  uint,
    claimant:     principal,
    claim-amount: uint,               ;; micro-STX requested
    filed-at:     uint,              ;; stacks-block-height
    description:  (string-ascii 256),
    status:       (string-ascii 16), ;; "pending" | "approved" | "denied" | "paid"
    resolved-at:  uint,              ;; 0 = unresolved
    paid-amount:  uint               ;; actual amount paid (0 if not yet paid)
  }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-registrar (addr principal))
  (match (map-get? registrars { registrar: addr })
    entry (get active entry)
    false
  )
)

(define-private (is-property-owner (property-id uint) (addr principal))
  (match (map-get? properties { property-id: property-id })
    prop (and (is-eq (get owner prop) addr) (get active prop))
    false
  )
)

(define-private (check-lien-active (lien-id uint) (acc bool))
  (if acc
    true
    (match (map-get? liens { lien-id: lien-id })
      lien (is-eq (get released-at lien) u0)
      false
    )
  )
)

(define-private (property-has-active-liens (property-id uint))
  (match (map-get? property-liens { property-id: property-id })
    lien-index
      (fold check-lien-active (get lien-ids lien-index) false)
    false
  )
)

(define-private (property-has-pending-transfer (property-id uint))
  (is-some (map-get? pending-transfers { property-id: property-id }))
)

(define-private (calculate-premium (coverage-amount uint))
  (/ (* coverage-amount INSURANCE-PREMIUM-BPS) BASIS-POINTS-DENOM)
)

(define-private (append-lien-to-property (property-id uint) (lien-id uint))
  (match (map-get? property-liens { property-id: property-id })
    existing
      (map-set property-liens
        { property-id: property-id }
        { lien-ids: (unwrap-panic (as-max-len? (append (get lien-ids existing) lien-id) u20)) }
      )
    ;; No existing lien index - create it
    (map-set property-liens
      { property-id: property-id }
      { lien-ids: (list lien-id) }
    )
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Add an approved registrar
(define-public (add-registrar (registrar principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? registrars { registrar: registrar })) ERR-ALREADY-REGISTRAR)
    (map-set registrars
      { registrar: registrar }
      { active: true, added-at: stacks-block-height, added-by: tx-sender }
    )
    (ok true)
  )
)

;; Revoke a registrar
(define-public (revoke-registrar (registrar principal))
  (let (
    (entry (unwrap! (map-get? registrars { registrar: registrar }) ERR-REGISTRAR-NOT-FOUND))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set registrars
      { registrar: registrar }
      (merge entry { active: false })
    )
    (ok true)
  )
)

;; Withdraw treasury funds (insurance premiums) - owner only
(define-public (withdraw-treasury (amount uint) (recipient principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-PARAM)
    (asserts! (<= amount (var-get treasury-balance)) ERR-INSUFFICIENT-FUNDS)
    (var-set treasury-balance (- (var-get treasury-balance) amount))
    (as-contract (stx-transfer? amount tx-sender recipient))
  )
)

;; ============================================================
;; PROPERTY REGISTRATION
;; ============================================================

;; Register a new property on-chain.
;; Can be called by the owner directly or by an approved registrar on behalf of the owner.
(define-public (register-property
    (parcel-id         (string-ascii 64))
    (legal-description (string-ascii 256))
    (owner             principal)
    (appraised-value   uint))
  (let (
    (caller tx-sender)
    (new-id (+ (var-get total-properties) u1))
  )
    ;; Caller must be owner or approved registrar
    (asserts!
      (or (is-eq caller owner) (is-registrar caller))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (> (len parcel-id) u0) ERR-INVALID-PARAM)
    (asserts! (> (len legal-description) u0) ERR-INVALID-PARAM)
    (asserts! (> appraised-value u0) ERR-INVALID-PRICE)
    ;; Ensure parcel is not already registered
    (asserts! (is-none (map-get? parcel-to-id { parcel-id: parcel-id })) ERR-PROPERTY-EXISTS)

    (map-set properties
      { property-id: new-id }
      {
        parcel-id:         parcel-id,
        legal-description: legal-description,
        owner:             owner,
        registered-at:     stacks-block-height,
        last-transfer-at:  stacks-block-height,
        appraised-value:   appraised-value,
        active:            true
      }
    )
    (map-set parcel-to-id
      { parcel-id: parcel-id }
      { property-id: new-id }
    )
    (var-set total-properties new-id)
    (ok new-id)
  )
)

;; Update the appraised value of a property (owner only)
(define-public (update-appraised-value (property-id uint) (new-value uint))
  (let (
    (prop (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner prop)) ERR-NOT-OWNER)
    (asserts! (get active prop) ERR-PROPERTY-NOT-FOUND)
    (asserts! (> new-value u0) ERR-INVALID-PRICE)
    (map-set properties
      { property-id: property-id }
      (merge prop { appraised-value: new-value })
    )
    (ok true)
  )
)

;; Archive / de-list a property (owner only, no active liens, no pending transfer)
(define-public (archive-property (property-id uint))
  (let (
    (prop (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner prop)) ERR-NOT-OWNER)
    (asserts! (get active prop) ERR-PROPERTY-NOT-FOUND)
    (asserts! (not (property-has-active-liens property-id)) ERR-PROPERTY-ENCUMBERED)
    (asserts! (not (property-has-pending-transfer property-id)) ERR-TRANSFER-PENDING)
    (map-set properties
      { property-id: property-id }
      (merge prop { active: false })
    )
    (ok true)
  )
)

;; ============================================================
;; OWNERSHIP TRANSFER (TWO-STEP WITH BITCOIN FINALITY ANCHOR)
;; ============================================================

;; Step 1: Seller initiates a transfer and buyer deposits funds into escrow.
;; The finality-block is set to current height + BTC-FINALITY-BLOCKS,
;; simulating waiting for Bitcoin confirmation depth before the deed moves.
(define-public (initiate-transfer
    (property-id  uint)
    (buyer        principal)
    (agreed-price uint)
    (btc-anchor   uint))   ;; caller provides the current Bitcoin block height (informational)
  (let (
    (prop   (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
    (seller tx-sender)
  )
    (asserts! (get active prop) ERR-PROPERTY-NOT-FOUND)
    (asserts! (is-eq seller (get owner prop)) ERR-NOT-OWNER)
    (asserts! (not (property-has-pending-transfer property-id)) ERR-TRANSFER-PENDING)
    (asserts! (not (property-has-active-liens property-id)) ERR-PROPERTY-ENCUMBERED)
    (asserts! (> agreed-price u0) ERR-INVALID-PRICE)
    (asserts! (not (is-eq buyer seller)) ERR-INVALID-PARAM)

    ;; Buyer transfers agreed-price into contract escrow
    (try! (stx-transfer? agreed-price buyer (as-contract tx-sender)))

    (map-set pending-transfers
      { property-id: property-id }
      {
        seller:           seller,
        buyer:            buyer,
        agreed-price:     agreed-price,
        initiated-at:     stacks-block-height,
        btc-anchor-block: btc-anchor,
        finality-block:   (+ stacks-block-height BTC-FINALITY-BLOCKS),
        escrow-held:      agreed-price
      }
    )
    (ok true)
  )
)

;; Step 2: Buyer accepts the deed after the finality window has passed.
;; Escrow is released to seller and ownership is transferred on-chain.
(define-public (accept-transfer (property-id uint))
  (let (
    (transfer (unwrap! (map-get? pending-transfers { property-id: property-id }) ERR-NO-TRANSFER-PENDING))
    (prop     (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get buyer transfer)) ERR-NOT-BUYER)
    ;; Enforce Bitcoin finality window
    (asserts! (>= stacks-block-height (get finality-block transfer)) ERR-INVALID-PARAM)

    ;; Release escrow to seller
    (try! (as-contract (stx-transfer? (get escrow-held transfer) tx-sender (get seller transfer))))

    ;; Transfer ownership
    (map-set properties
      { property-id: property-id }
      (merge prop {
        owner:            (get buyer transfer),
        last-transfer-at: stacks-block-height
      })
    )

    ;; Invalidate any existing insurance policy (new owner must get their own)
    (match (map-get? property-policy { property-id: property-id })
      pol-ref
        (match (map-get? insurance-policies { policy-id: (get policy-id pol-ref) })
          policy
            (map-set insurance-policies
              { policy-id: (get policy-id pol-ref) }
              (merge policy { active: false })
            )
          true
        )
      true
    )
    (map-delete property-policy { property-id: property-id })

    ;; Remove pending transfer record
    (map-delete pending-transfers { property-id: property-id })
    (ok true)
  )
)

;; Cancel a pending transfer - funds returned to buyer (seller or buyer may cancel)
(define-public (cancel-transfer (property-id uint))
  (let (
    (transfer (unwrap! (map-get? pending-transfers { property-id: property-id }) ERR-NO-TRANSFER-PENDING))
  )
    ;; Only seller or buyer may cancel
    (asserts!
      (or (is-eq tx-sender (get seller transfer)) (is-eq tx-sender (get buyer transfer)))
      ERR-NOT-AUTHORIZED
    )
    ;; Return escrow to buyer
    (try! (as-contract (stx-transfer? (get escrow-held transfer) tx-sender (get buyer transfer))))
    (map-delete pending-transfers { property-id: property-id })
    (ok true)
  )
)

;; ============================================================
;; LIEN MANAGEMENT
;; ============================================================

;; Record a new lien against a property.
;; The property owner must authorize the recording (or contract owner for regulatory liens).
(define-public (record-lien
    (property-id uint)
    (lien-type   (string-ascii 32))
    (amount      uint)
    (notes       (string-ascii 128)))
  (let (
    (prop   (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
    (new-id (+ (var-get total-liens) u1))
  )
    (asserts! (get active prop) ERR-PROPERTY-NOT-FOUND)
    (asserts! (> amount u0) ERR-INVALID-PRICE)
    (asserts! (<= amount MAX-LIEN-AMOUNT) ERR-INVALID-PARAM)
    (asserts! (> (len lien-type) u0) ERR-INVALID-PARAM)
    ;; Only owner or contract owner can authorize a lien recording
    (asserts!
      (or (is-eq tx-sender (get owner prop)) (is-contract-owner))
      ERR-NOT-AUTHORIZED
    )

    (map-set liens
      { lien-id: new-id }
      {
        property-id:  property-id,
        lienholder:   tx-sender,
        lien-type:    lien-type,
        amount:       amount,
        recorded-at:  stacks-block-height,
        released-at:  u0,
        notes:        notes
      }
    )
    (append-lien-to-property property-id new-id)
    (var-set total-liens new-id)
    (ok new-id)
  )
)

;; Release a lien - only the lienholder who recorded it may release it
(define-public (release-lien (lien-id uint))
  (let (
    (lien (unwrap! (map-get? liens { lien-id: lien-id }) ERR-LIEN-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get lienholder lien)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get released-at lien) u0) ERR-LIEN-NOT-FOUND)
    (map-set liens
      { lien-id: lien-id }
      (merge lien { released-at: stacks-block-height })
    )
    (ok true)
  )
)

;; ============================================================
;; TITLE INSURANCE
;; ============================================================

;; Purchase a title insurance policy for a property.
;; Premium = INSURANCE-PREMIUM-BPS basis points of coverage-amount.
;; Only one active policy per property at a time.
(define-public (purchase-insurance
    (property-id     uint)
    (coverage-amount uint))
  (let (
    (prop       (unwrap! (map-get? properties { property-id: property-id }) ERR-PROPERTY-NOT-FOUND))
    (premium    (calculate-premium coverage-amount))
    (new-id     (+ (var-get total-policies) u1))
    (expires-at (+ stacks-block-height INSURANCE-DURATION-BLOCKS))
  )
    (asserts! (get active prop) ERR-PROPERTY-NOT-FOUND)
    (asserts! (is-eq tx-sender (get owner prop)) ERR-NOT-OWNER)
    (asserts! (> coverage-amount u0) ERR-INVALID-PRICE)
    (asserts! (> premium u0) ERR-INVALID-PRICE)

    ;; Ensure no currently active policy already exists
    (match (map-get? property-policy { property-id: property-id })
      pol-ref
        (match (map-get? insurance-policies { policy-id: (get policy-id pol-ref) })
          existing-policy
            (asserts!
              (or (not (get active existing-policy))
                  (< (get expires-at existing-policy) stacks-block-height))
              ERR-INSURANCE-EXISTS
            )
          true
        )
      true
    )

    ;; Collect premium into contract treasury
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    (var-set treasury-balance (+ (var-get treasury-balance) premium))

    (map-set insurance-policies
      { policy-id: new-id }
      {
        property-id:     property-id,
        insured:         tx-sender,
        coverage-amount: coverage-amount,
        premium-paid:    premium,
        issued-at:       stacks-block-height,
        expires-at:      expires-at,
        active:          true
      }
    )
    (map-set property-policy
      { property-id: property-id }
      { policy-id: new-id }
    )
    (var-set total-policies new-id)
    (ok new-id)
  )
)

;; File an insurance claim against an active policy
(define-public (file-claim
    (policy-id    uint)
    (claim-amount uint)
    (description  (string-ascii 256)))
  (let (
    (policy  (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-INSURANCE-NOT-FOUND))
    (new-id  (+ (var-get total-claims) u1))
  )
    (asserts! (get active policy) ERR-INSURANCE-NOT-FOUND)
    (asserts! (>= (get expires-at policy) stacks-block-height) ERR-INSURANCE-EXPIRED)
    (asserts! (is-eq tx-sender (get insured policy)) ERR-NOT-AUTHORIZED)
    (asserts! (> claim-amount u0) ERR-INVALID-PRICE)
    (asserts! (<= claim-amount (get coverage-amount policy)) ERR-INVALID-PARAM)
    (asserts! (> (len description) u0) ERR-INVALID-PARAM)

    (map-set insurance-claims
      { claim-id: new-id }
      {
        policy-id:    policy-id,
        property-id:  (get property-id policy),
        claimant:     tx-sender,
        claim-amount: claim-amount,
        filed-at:     stacks-block-height,
        description:  description,
        status:       "pending",
        resolved-at:  u0,
        paid-amount:  u0
      }
    )
    (var-set total-claims new-id)
    (ok new-id)
  )
)

;; Approve and pay an insurance claim (contract owner / insurer only)
(define-public (approve-claim (claim-id uint))
  (let (
    (claim  (unwrap! (map-get? insurance-claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
    (policy (unwrap! (map-get? insurance-policies { policy-id: (get policy-id claim) }) ERR-INSURANCE-NOT-FOUND))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status claim) "pending") ERR-CLAIM-RESOLVED)
    (asserts! (<= (get claim-amount claim) (var-get treasury-balance)) ERR-INSUFFICIENT-FUNDS)

    ;; Pay claim from treasury
    (var-set treasury-balance (- (var-get treasury-balance) (get claim-amount claim)))
    (try! (as-contract (stx-transfer? (get claim-amount claim) tx-sender (get claimant claim))))

    (map-set insurance-claims
      { claim-id: claim-id }
      (merge claim {
        status:      "paid",
        resolved-at: stacks-block-height,
        paid-amount: (get claim-amount claim)
      })
    )
    (ok true)
  )
)

;; Deny an insurance claim (contract owner / insurer only)
(define-public (deny-claim (claim-id uint))
  (let (
    (claim (unwrap! (map-get? insurance-claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status claim) "pending") ERR-CLAIM-RESOLVED)
    (map-set insurance-claims
      { claim-id: claim-id }
      (merge claim {
        status:      "denied",
        resolved-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get full property record by numeric ID
(define-read-only (get-property (property-id uint))
  (map-get? properties { property-id: property-id })
)

;; Look up a property record by its parcel ID string
(define-read-only (get-property-by-parcel (parcel-id (string-ascii 64)))
  (match (map-get? parcel-to-id { parcel-id: parcel-id })
    ref (map-get? properties { property-id: (get property-id ref) })
    none
  )
)

;; Get the numeric property-id for a given parcel string
(define-read-only (get-property-id-by-parcel (parcel-id (string-ascii 64)))
  (map-get? parcel-to-id { parcel-id: parcel-id })
)

;; Get the pending transfer record for a property
(define-read-only (get-pending-transfer (property-id uint))
  (map-get? pending-transfers { property-id: property-id })
)

;; Get a single lien record by ID
(define-read-only (get-lien (lien-id uint))
  (map-get? liens { lien-id: lien-id })
)

;; Get all lien IDs recorded against a property
(define-read-only (get-property-lien-ids (property-id uint))
  (map-get? property-liens { property-id: property-id })
)

;; Check whether a property has any active (unreleased) liens
(define-read-only (has-active-liens (property-id uint))
  (property-has-active-liens property-id)
)

;; Get an insurance policy by ID
(define-read-only (get-policy (policy-id uint))
  (map-get? insurance-policies { policy-id: policy-id })
)

;; Get the active insurance policy for a property
(define-read-only (get-property-policy (property-id uint))
  (match (map-get? property-policy { property-id: property-id })
    ref (map-get? insurance-policies { policy-id: (get policy-id ref) })
    none
  )
)

;; Get an insurance claim by ID
(define-read-only (get-claim (claim-id uint))
  (map-get? insurance-claims { claim-id: claim-id })
)

;; Quote the premium cost for a given coverage amount
(define-read-only (quote-premium (coverage-amount uint))
  (ok (calculate-premium coverage-amount))
)

;; Get registrar record
(define-read-only (get-registrar (registrar principal))
  (map-get? registrars { registrar: registrar })
)

;; Get global protocol statistics
(define-read-only (get-stats)
  (ok {
    total-properties: (var-get total-properties),
    total-liens:      (var-get total-liens),
    total-policies:   (var-get total-policies),
    total-claims:     (var-get total-claims),
    treasury-balance: (var-get treasury-balance),
    current-block:    stacks-block-height
  })
)

;; Determine whether a property title is considered "clear":
;; active record + no pending transfers + no active liens.
;; Also reports whether a valid (non-expired) insurance policy is in force.
(define-read-only (is-title-clear (property-id uint))
  (match (map-get? properties { property-id: property-id })
    prop
      (let (
        (no-liens    (not (property-has-active-liens property-id)))
        (no-transfer (not (property-has-pending-transfer property-id)))
        (is-active   (get active prop))
        (insured
          (match (map-get? property-policy { property-id: property-id })
            pol-ref
              (match (map-get? insurance-policies { policy-id: (get policy-id pol-ref) })
                policy (and (get active policy) (>= (get expires-at policy) stacks-block-height))
                false
              )
            false
          )
        )
      )
        (ok {
          clear:   (and is-active no-liens no-transfer),
          insured: insured,
          owner:   (get owner prop)
        })
      )
    ERR-PROPERTY-NOT-FOUND
  )
)
