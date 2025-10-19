;; Bitcoin Collateralized Lending Protocol
;; A robust lending system with collateral management, liquidation, and interest accrual

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-insufficient-collateral (err u101))
(define-constant err-loan-not-found (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-loan-already-exists (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-liquidation-not-allowed (err u106))
(define-constant err-repayment-failed (err u107))
(define-constant err-transfer-failed (err u108))

;; Protocol parameters
(define-data-var collateral-ratio uint u150) ;; 150% - means 1.5x collateral required
(define-data-var liquidation-threshold uint u120) ;; 120% - liquidation happens below this
(define-data-var interest-rate uint u500) ;; 5% annual (500 basis points)
(define-data-var protocol-fee uint u50) ;; 0.5% protocol fee
(define-data-var total-loans uint u0)
(define-data-var protocol-reserves uint u0)

;; Data structures
(define-map loans
    { borrower: principal }
    {
        collateral-amount: uint,
        loan-amount: uint,
        interest-accrued: uint,
        timestamp: uint,
        active: bool
    }
)

(define-map user-balances principal uint)

;; Read-only functions
(define-read-only (get-loan (borrower principal))
    (map-get? loans { borrower: borrower })
)

(define-read-only (get-user-balance (user principal))
    (default-to u0 (map-get? user-balances user))
)

(define-read-only (get-collateral-ratio)
    (var-get collateral-ratio)
)

(define-read-only (get-liquidation-threshold)
    (var-get liquidation-threshold)
)

(define-read-only (get-interest-rate)
    (var-get interest-rate)
)

(define-read-only (get-protocol-reserves)
    (var-get protocol-reserves)
)

(define-read-only (calculate-interest (loan-amount uint) (blocks-elapsed uint))
    (let (
        (annual-rate (var-get interest-rate))
        (blocks-per-year u52560) ;; Approximately 1 block per 10 minutes
        (interest (/ (* (* loan-amount annual-rate) blocks-elapsed) (* blocks-per-year u10000)))
    )
        interest
    )
)

(define-read-only (get-loan-health (borrower principal))
    (match (get-loan borrower)
        loan-data
        (let (
            (total-debt (+ (get loan-amount loan-data) (get interest-accrued loan-data)))
            (collateral (get collateral-amount loan-data))
            (health-ratio (if (> total-debt u0)
                (/ (* collateral u100) total-debt)
                u0))
        )
            (ok health-ratio)
        )
        (err err-loan-not-found)
    )
)

;; Private functions
(define-private (update-interest (borrower principal))
    (match (get-loan borrower)
        loan-data
        (let (
            (blocks-elapsed (- block-height (get timestamp loan-data)))
            (new-interest (calculate-interest (get loan-amount loan-data) blocks-elapsed))
            (total-interest (+ (get interest-accrued loan-data) new-interest))
        )
            (map-set loans
                { borrower: borrower }
                (merge loan-data {
                    interest-accrued: total-interest,
                    timestamp: block-height
                })
            )
            (ok total-interest)
        )
        (err err-loan-not-found)
    )
)

;; Public functions
(define-public (deposit (amount uint))
    (begin
        (asserts! (> amount u0) err-invalid-amount)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set user-balances tx-sender 
            (+ (get-user-balance tx-sender) amount))
        (ok true)
    )
)

(define-public (withdraw (amount uint))
    (let (
        (balance (get-user-balance tx-sender))
    )
        (asserts! (>= balance amount) err-insufficient-balance)
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        (map-set user-balances tx-sender (- balance amount))
        (ok true)
    )
)

(define-public (create-loan (collateral uint) (loan-amount uint))
    (let (
        (required-collateral (/ (* loan-amount (var-get collateral-ratio)) u100))
        (fee (/ (* loan-amount (var-get protocol-fee)) u10000))
        (net-loan (- loan-amount fee))
    )
        (asserts! (> collateral u0) err-invalid-amount)
        (asserts! (> loan-amount u0) err-invalid-amount)
        (asserts! (is-none (get-loan tx-sender)) err-loan-already-exists)
        (asserts! (>= collateral required-collateral) err-insufficient-collateral)
        
        ;; Transfer collateral
        (try! (stx-transfer? collateral tx-sender (as-contract tx-sender)))
        
        ;; Create loan record
        (map-set loans
            { borrower: tx-sender }
            {
                collateral-amount: collateral,
                loan-amount: loan-amount,
                interest-accrued: u0,
                timestamp: block-height,
                active: true
            }
        )
        
        ;; Update protocol state
        (var-set total-loans (+ (var-get total-loans) u1))
        (var-set protocol-reserves (+ (var-get protocol-reserves) fee))
        
        ;; Transfer loan amount to borrower
        (try! (as-contract (stx-transfer? net-loan tx-sender tx-sender)))
        (ok net-loan)
    )
)

(define-public (repay-loan)
    (match (get-loan tx-sender)
        loan-data
        (let (
            (updated-interest (unwrap! (update-interest tx-sender) err-repayment-failed))
            (total-debt (+ (get loan-amount loan-data) updated-interest))
            (collateral (get collateral-amount loan-data))
        )
            (asserts! (get active loan-data) err-loan-not-found)
            
            ;; Transfer repayment
            (try! (stx-transfer? total-debt tx-sender (as-contract tx-sender)))
            
            ;; Return collateral
            (try! (as-contract (stx-transfer? collateral tx-sender tx-sender)))
            
            ;; Mark loan as inactive
            (map-set loans
                { borrower: tx-sender }
                (merge loan-data { active: false })
            )
            
            (ok total-debt)
        )
        err-loan-not-found
    )
)

(define-public (add-collateral (amount uint))
    (match (get-loan tx-sender)
        loan-data
        (begin
            (asserts! (> amount u0) err-invalid-amount)
            (asserts! (get active loan-data) err-loan-not-found)
            
            (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
            
            (map-set loans
                { borrower: tx-sender }
                (merge loan-data {
                    collateral-amount: (+ (get collateral-amount loan-data) amount)
                })
            )
            (ok true)
        )
        err-loan-not-found
    )
)

(define-public (liquidate (borrower principal))
    (match (get-loan borrower)
        loan-data
        (let (
            (updated-interest (unwrap! (update-interest borrower) err-liquidation-not-allowed))
            (total-debt (+ (get loan-amount loan-data) updated-interest))
            (collateral (get collateral-amount loan-data))
            (health-ratio (/ (* collateral u100) total-debt))
        )
            (asserts! (get active loan-data) err-loan-not-found)
            (asserts! (< health-ratio (var-get liquidation-threshold)) err-liquidation-not-allowed)
            
            ;; Liquidator pays the debt
            (try! (stx-transfer? total-debt tx-sender (as-contract tx-sender)))
            
            ;; Liquidator receives collateral
            (try! (as-contract (stx-transfer? collateral tx-sender tx-sender)))
            
            ;; Mark loan as inactive
            (map-set loans
                { borrower: borrower }
                (merge loan-data { active: false })
            )
            
            (ok collateral)
        )
        err-loan-not-found
    )
)

;; Admin functions
(define-public (set-collateral-ratio (new-ratio uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set collateral-ratio new-ratio)
        (ok true)
    )
)

(define-public (set-interest-rate (new-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set interest-rate new-rate)
        (ok true)
    )
)

(define-public (withdraw-reserves (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get protocol-reserves)) err-insufficient-balance)
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set protocol-reserves (- (var-get protocol-reserves) amount))
        (ok true)
    )
)