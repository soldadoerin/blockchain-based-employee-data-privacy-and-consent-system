;; title: data-consent-contract
;; version: 1.0.0
;; summary: Smart contract that manages employee consent permissions for data access and sharing
;; description: This contract enables employees to grant, revoke, and manage consent permissions
;;              for various entities (HR, payroll, third-party systems) to access their personal data.
;;              It provides granular control with purpose-specific permissions and time-bound access.

;; Constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-CONSENT-NOT-FOUND (err u101))
(define-constant ERR-INVALID-EXPIRY (err u102))
(define-constant ERR-CONSENT-EXPIRED (err u103))
(define-constant ERR-ALREADY-EXISTS (err u104))
(define-constant ERR-INVALID-PURPOSE (err u105))
(define-constant ERR-INVALID-ENTITY (err u106))

(define-constant CONTRACT-OWNER tx-sender)

;; Purpose types
(define-constant PURPOSE-HR u1)
(define-constant PURPOSE-PAYROLL u2)
(define-constant PURPOSE-THIRD-PARTY u3)
(define-constant PURPOSE-BENEFITS u4)
(define-constant PURPOSE-PERFORMANCE u5)

;; Data Variables
(define-data-var total-consents uint u0)
(define-data-var total-revocations uint u0)

;; Data Maps
;; Maps (employee, entity, purpose) -> consent details
(define-map consents
  { employee: principal, entity: principal, purpose: uint }
  {
    granted-at: uint,
    expires-at: uint,
    is-active: bool,
    data-categories: (list 10 (string-ascii 50)),
    consent-id: uint
  }
)

;; Maps consent-id -> consent record for easy lookup
(define-map consent-by-id
  uint
  { employee: principal, entity: principal, purpose: uint }
)

;; Maps employee -> list of active consent IDs
(define-map employee-consents
  principal
  (list 100 uint)
)

;; Maps entity -> list of received consent IDs
(define-map entity-consents
  principal
  (list 100 uint)
)

;; Consent history for audit trail
(define-map consent-history
  uint
  (list 50 { action: (string-ascii 20), timestamp: uint, actor: principal })
)

;; Public Functions

;; Grant consent to an entity for a specific purpose
(define-public (grant-consent (entity principal) (purpose uint) (expires-at uint) (data-categories (list 10 (string-ascii 50))))
  (let
    (
      (employee tx-sender)
      (consent-id (+ (var-get total-consents) u1))
    )
    ;; Validations
    (asserts! (is-valid-purpose purpose) ERR-INVALID-PURPOSE)
    (asserts! (> expires-at stacks-block-height) ERR-INVALID-EXPIRY)
    (asserts! (not (is-eq entity employee)) ERR-INVALID-ENTITY)
    (asserts! (is-none (map-get? consents { employee: employee, entity: entity, purpose: purpose })) ERR-ALREADY-EXISTS)
    
    ;; Create consent record
    (map-set consents
      { employee: employee, entity: entity, purpose: purpose }
      {
        granted-at: stacks-block-height,
        expires-at: expires-at,
        is-active: true,
        data-categories: data-categories,
        consent-id: consent-id
      }
    )
    
    ;; Update consent-by-id mapping
    (map-set consent-by-id consent-id { employee: employee, entity: entity, purpose: purpose })
    
    ;; Update employee consents list
    (map-set employee-consents employee 
      (unwrap! (as-max-len? (append (default-to (list) (map-get? employee-consents employee)) consent-id) u100) ERR-ALREADY-EXISTS)
    )
    
    ;; Update entity consents list
    (map-set entity-consents entity
      (unwrap! (as-max-len? (append (default-to (list) (map-get? entity-consents entity)) consent-id) u100) ERR-ALREADY-EXISTS)
    )
    
    ;; Record in history
    (map-set consent-history consent-id
      (list { action: "granted", timestamp: stacks-block-height, actor: employee })
    )
    
    ;; Increment total consents
    (var-set total-consents consent-id)
    
    (ok consent-id)
  )
)

;; Revoke consent
(define-public (revoke-consent (entity principal) (purpose uint))
  (let
    (
      (employee tx-sender)
      (consent-data (unwrap! (map-get? consents { employee: employee, entity: entity, purpose: purpose }) ERR-CONSENT-NOT-FOUND))
      (consent-id (get consent-id consent-data))
    )
    ;; Verify consent is active
    (asserts! (get is-active consent-data) ERR-CONSENT-NOT-FOUND)
    
    ;; Update consent to inactive
    (map-set consents
      { employee: employee, entity: entity, purpose: purpose }
      (merge consent-data { is-active: false })
    )
    
    ;; Add to history
    (map-set consent-history consent-id
      (unwrap! (as-max-len? 
        (append 
          (default-to (list) (map-get? consent-history consent-id))
          { action: "revoked", timestamp: stacks-block-height, actor: employee }
        )
        u50
      ) ERR-ALREADY-EXISTS)
    )
    
    ;; Increment revocations counter
    (var-set total-revocations (+ (var-get total-revocations) u1))
    
    (ok true)
  )
)

;; Update consent expiry
(define-public (update-expiry (entity principal) (purpose uint) (new-expiry uint))
  (let
    (
      (employee tx-sender)
      (consent-data (unwrap! (map-get? consents { employee: employee, entity: entity, purpose: purpose }) ERR-CONSENT-NOT-FOUND))
      (consent-id (get consent-id consent-data))
    )
    ;; Validations
    (asserts! (get is-active consent-data) ERR-CONSENT-NOT-FOUND)
    (asserts! (> new-expiry stacks-block-height) ERR-INVALID-EXPIRY)
    
    ;; Update expiry
    (map-set consents
      { employee: employee, entity: entity, purpose: purpose }
      (merge consent-data { expires-at: new-expiry })
    )
    
    ;; Add to history
    (map-set consent-history consent-id
      (unwrap! (as-max-len?
        (append
          (default-to (list) (map-get? consent-history consent-id))
          { action: "expiry-updated", timestamp: stacks-block-height, actor: employee }
        )
        u50
      ) ERR-ALREADY-EXISTS)
    )
    
    (ok true)
  )
)

;; Reactivate a previously revoked consent
(define-public (reactivate-consent (entity principal) (purpose uint) (new-expiry uint))
  (let
    (
      (employee tx-sender)
      (consent-data (unwrap! (map-get? consents { employee: employee, entity: entity, purpose: purpose }) ERR-CONSENT-NOT-FOUND))
      (consent-id (get consent-id consent-data))
    )
    ;; Verify consent exists but is inactive
    (asserts! (not (get is-active consent-data)) ERR-ALREADY-EXISTS)
    (asserts! (> new-expiry stacks-block-height) ERR-INVALID-EXPIRY)
    
    ;; Reactivate consent
    (map-set consents
      { employee: employee, entity: entity, purpose: purpose }
      (merge consent-data { is-active: true, expires-at: new-expiry, granted-at: stacks-block-height })
    )
    
    ;; Add to history
    (map-set consent-history consent-id
      (unwrap! (as-max-len?
        (append
          (default-to (list) (map-get? consent-history consent-id))
          { action: "reactivated", timestamp: stacks-block-height, actor: employee }
        )
        u50
      ) ERR-ALREADY-EXISTS)
    )
    
    (ok true)
  )
)

;; Read-Only Functions

;; Check if consent is valid and active
(define-read-only (is-consent-valid (employee principal) (entity principal) (purpose uint))
  (match (map-get? consents { employee: employee, entity: entity, purpose: purpose })
    consent-data
      (and
        (get is-active consent-data)
        (<= stacks-block-height (get expires-at consent-data))
      )
    false
  )
)

;; Get consent details
(define-read-only (get-consent (employee principal) (entity principal) (purpose uint))
  (map-get? consents { employee: employee, entity: entity, purpose: purpose })
)

;; Get consent by ID
(define-read-only (get-consent-by-id (consent-id uint))
  (match (map-get? consent-by-id consent-id)
    key-data (map-get? consents key-data)
    none
  )
)

;; Get all consent IDs for an employee
(define-read-only (get-employee-consents (employee principal))
  (default-to (list) (map-get? employee-consents employee))
)

;; Get all consent IDs for an entity
(define-read-only (get-entity-consents (entity principal))
  (default-to (list) (map-get? entity-consents entity))
)

;; Get consent history
(define-read-only (get-consent-history (consent-id uint))
  (default-to (list) (map-get? consent-history consent-id))
)

;; Get total consents granted
(define-read-only (get-total-consents)
  (ok (var-get total-consents))
)

;; Get total revocations
(define-read-only (get-total-revocations)
  (ok (var-get total-revocations))
)

;; Check if purpose is valid
(define-read-only (is-valid-purpose (purpose uint))
  (or
    (is-eq purpose PURPOSE-HR)
    (is-eq purpose PURPOSE-PAYROLL)
    (is-eq purpose PURPOSE-THIRD-PARTY)
    (is-eq purpose PURPOSE-BENEFITS)
    (is-eq purpose PURPOSE-PERFORMANCE)
  )
)

;; Get purpose name
(define-read-only (get-purpose-name (purpose uint))
  (if (is-eq purpose PURPOSE-HR)
    (some "HR")
    (if (is-eq purpose PURPOSE-PAYROLL)
      (some "Payroll")
      (if (is-eq purpose PURPOSE-THIRD-PARTY)
        (some "Third-Party")
        (if (is-eq purpose PURPOSE-BENEFITS)
          (some "Benefits")
          (if (is-eq purpose PURPOSE-PERFORMANCE)
            (some "Performance")
            none
          )
        )
      )
    )
  )
)

