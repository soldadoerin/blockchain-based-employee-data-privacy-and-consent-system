;; title: data-access-audit-contract
;; version: 1.0.0
;; summary: Smart contract that logs every data access request and usage event immutably for transparency
;; description: This contract provides comprehensive audit logging for all employee data access events,
;;              including access requests, data usage, and compliance reporting. All logs are immutable
;;              and stored on-chain for transparency and regulatory compliance.

;; Constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INVALID-ACCESS-TYPE (err u201))
(define-constant ERR-LOG-NOT-FOUND (err u202))
(define-constant ERR-INVALID-STATUS (err u203))
(define-constant ERR-INVALID-EMPLOYEE (err u204))
(define-constant ERR-INVALID-ENTITY (err u205))
(define-constant ERR-LIST-LIMIT (err u206))

(define-constant CONTRACT-OWNER tx-sender)

;; Access types
(define-constant ACCESS-TYPE-READ u1)
(define-constant ACCESS-TYPE-WRITE u2)
(define-constant ACCESS-TYPE-SHARE u3)
(define-constant ACCESS-TYPE-DOWNLOAD u4)
(define-constant ACCESS-TYPE-EXPORT u5)

;; Access status
(define-constant STATUS-REQUESTED u1)
(define-constant STATUS-APPROVED u2)
(define-constant STATUS-DENIED u3)
(define-constant STATUS-COMPLETED u4)
(define-constant STATUS-FAILED u5)

;; Data Variables
(define-data-var total-access-logs uint u0)
(define-data-var total-requests uint u0)
(define-data-var total-approved-requests uint u0)
(define-data-var total-denied-requests uint u0)

;; Data Maps

;; Main access log storage
(define-map access-logs
  uint
  {
    employee: principal,
    entity: principal,
    access-type: uint,
    purpose: (string-ascii 100),
    data-categories: (list 10 (string-ascii 50)),
    timestamp: uint,
    status: uint,
    ip-hash: (optional (buff 32)),
    notes: (string-ascii 200)
  }
)

;; Maps employee -> list of their access log IDs
(define-map employee-access-logs
  principal
  (list 200 uint)
)

;; Maps entity -> list of their access log IDs
(define-map entity-access-logs
  principal
  (list 200 uint)
)

;; Maps date (block range) -> list of log IDs for time-based queries
(define-map logs-by-date-range
  { start-block: uint, end-block: uint }
  (list 500 uint)
)

;; Detailed usage events for each access log
(define-map usage-events
  uint
  (list 50 {
    event-type: (string-ascii 50),
    timestamp: uint,
    details: (string-ascii 200),
    actor: principal
  })
)

;; Access patterns for anomaly detection
(define-map access-patterns
  { employee: principal, entity: principal }
  {
    total-accesses: uint,
    last-access: uint,
    access-frequency: uint,
    flagged: bool
  }
)

;; Compliance reports
(define-map compliance-reports
  uint
  {
    report-type: (string-ascii 50),
    generated-at: uint,
    period-start: uint,
    period-end: uint,
    total-logs: uint,
    generated-by: principal
  }
)

(define-data-var total-reports uint u0)

;; Public Functions

;; Log an access request
(define-public (log-access-request 
  (employee principal) 
  (access-type uint) 
  (purpose (string-ascii 100)) 
  (data-categories (list 10 (string-ascii 50)))
  (ip-hash (optional (buff 32)))
)
  (let
    (
      (entity tx-sender)
      (log-id (+ (var-get total-access-logs) u1))
    )
    ;; Validations
    (asserts! (is-valid-access-type access-type) ERR-INVALID-ACCESS-TYPE)
    (asserts! (not (is-eq entity employee)) ERR-INVALID-ENTITY)
    
    ;; Create access log
    (map-set access-logs log-id
      {
        employee: employee,
        entity: entity,
        access-type: access-type,
        purpose: purpose,
        data-categories: data-categories,
        timestamp: stacks-block-height,
        status: STATUS-REQUESTED,
        ip-hash: ip-hash,
        notes: ""
      }
    )
    
    ;; Update employee access logs
    (map-set employee-access-logs employee
      (unwrap! (as-max-len? 
        (append (default-to (list) (map-get? employee-access-logs employee)) log-id) 
        u200
      ) ERR-LIST-LIMIT)
    )
    
    ;; Update entity access logs
    (map-set entity-access-logs entity
      (unwrap! (as-max-len?
        (append (default-to (list) (map-get? entity-access-logs entity)) log-id)
        u200
      ) ERR-LIST-LIMIT)
    )
    
    ;; Initialize usage events
    (map-set usage-events log-id
      (list { event-type: "request-created", timestamp: stacks-block-height, details: "Access request initiated", actor: entity })
    )
    
    ;; Update counters
    (var-set total-access-logs log-id)
    (var-set total-requests (+ (var-get total-requests) u1))
    
    (ok log-id)
  )
)

;; Update access request status
(define-public (update-access-status (log-id uint) (new-status uint) (notes (string-ascii 200)))
  (let
    (
      (log-data (unwrap! (map-get? access-logs log-id) ERR-LOG-NOT-FOUND))
      (employee (get employee log-data))
    )
    ;; Verify caller is the employee
    (asserts! (is-eq tx-sender employee) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-status new-status) ERR-INVALID-STATUS)
    
    ;; Update log status
    (map-set access-logs log-id
      (merge log-data { status: new-status, notes: notes })
    )
    
    ;; Add usage event
    (map-set usage-events log-id
      (unwrap! (as-max-len?
        (append
          (default-to (list) (map-get? usage-events log-id))
          { event-type: "status-updated", timestamp: stacks-block-height, details: notes, actor: tx-sender }
        )
        u50
      ) ERR-LIST-LIMIT)
    )
    
    ;; Update approval/denial counters
    (if (is-eq new-status STATUS-APPROVED)
      (var-set total-approved-requests (+ (var-get total-approved-requests) u1))
      (if (is-eq new-status STATUS-DENIED)
        (var-set total-denied-requests (+ (var-get total-denied-requests) u1))
        true
      )
    )
    
    (ok true)
  )
)

;; Log a usage event
(define-public (log-usage-event 
  (log-id uint) 
  (event-type (string-ascii 50)) 
  (details (string-ascii 100))
)
  (let
    (
      (log-data (unwrap! (map-get? access-logs log-id) ERR-LOG-NOT-FOUND))
      (entity (get entity log-data))
      (employee (get employee log-data))
    )
    ;; Verify caller is the entity
    (asserts! (is-eq tx-sender entity) ERR-NOT-AUTHORIZED)
    
    ;; Add usage event
    (map-set usage-events log-id
      (unwrap! (as-max-len?
        (append
          (default-to (list) (map-get? usage-events log-id))
          { event-type: event-type, timestamp: stacks-block-height, details: details, actor: entity }
        )
        u50
      ) ERR-LIST-LIMIT)
    )
    
    ;; Update access pattern
    (match (map-get? access-patterns { employee: employee, entity: entity })
      pattern-data
        (map-set access-patterns { employee: employee, entity: entity }
          {
            total-accesses: (+ (get total-accesses pattern-data) u1),
            last-access: stacks-block-height,
            access-frequency: (/ (+ (get total-accesses pattern-data) u1) (- stacks-block-height (get last-access pattern-data))),
            flagged: (get flagged pattern-data)
          }
        )
      (map-set access-patterns { employee: employee, entity: entity }
        {
          total-accesses: u1,
          last-access: stacks-block-height,
          access-frequency: u0,
          flagged: false
        }
      )
    )
    
    (ok true)
  )
)

;; Flag suspicious access pattern
(define-public (flag-access-pattern (employee principal) (entity principal) (flag bool))
  (let
    (
      (pattern-data (unwrap! (map-get? access-patterns { employee: employee, entity: entity }) ERR-LOG-NOT-FOUND))
    )
    ;; Only employee can flag/unflag
    (asserts! (is-eq tx-sender employee) ERR-NOT-AUTHORIZED)
    
    (map-set access-patterns { employee: employee, entity: entity }
      (merge pattern-data { flagged: flag })
    )
    
    (ok true)
  )
)

;; Generate compliance report
(define-public (generate-compliance-report 
  (report-type (string-ascii 50))
  (period-start uint)
  (period-end uint)
)
  (let
    (
      (report-id (+ (var-get total-reports) u1))
      (total-logs (var-get total-access-logs))
    )
    ;; Create report
    (map-set compliance-reports report-id
      {
        report-type: report-type,
        generated-at: stacks-block-height,
        period-start: period-start,
        period-end: period-end,
        total-logs: total-logs,
        generated-by: tx-sender
      }
    )
    
    (var-set total-reports report-id)
    
    (ok report-id)
  )
)

;; Read-Only Functions

;; Get access log by ID
(define-read-only (get-access-log (log-id uint))
  (map-get? access-logs log-id)
)

;; Get access logs for an employee
(define-read-only (get-employee-access-logs (employee principal))
  (default-to (list) (map-get? employee-access-logs employee))
)

;; Get access logs for an entity
(define-read-only (get-entity-access-logs (entity principal))
  (default-to (list) (map-get? entity-access-logs entity))
)

;; Get usage events for a log
(define-read-only (get-usage-events (log-id uint))
  (default-to (list) (map-get? usage-events log-id))
)

;; Get access pattern
(define-read-only (get-access-pattern (employee principal) (entity principal))
  (map-get? access-patterns { employee: employee, entity: entity })
)

;; Get compliance report
(define-read-only (get-compliance-report (report-id uint))
  (map-get? compliance-reports report-id)
)

;; Get statistics
(define-read-only (get-total-access-logs)
  (ok (var-get total-access-logs))
)

(define-read-only (get-total-requests)
  (ok (var-get total-requests))
)

(define-read-only (get-total-approved-requests)
  (ok (var-get total-approved-requests))
)

(define-read-only (get-total-denied-requests)
  (ok (var-get total-denied-requests))
)

(define-read-only (get-approval-rate)
  (let
    (
      (total (var-get total-requests))
      (approved (var-get total-approved-requests))
    )
    (if (> total u0)
      (ok (/ (* approved u100) total))
      (ok u0)
    )
  )
)

;; Check if access type is valid
(define-read-only (is-valid-access-type (access-type uint))
  (or
    (is-eq access-type ACCESS-TYPE-READ)
    (is-eq access-type ACCESS-TYPE-WRITE)
    (is-eq access-type ACCESS-TYPE-SHARE)
    (is-eq access-type ACCESS-TYPE-DOWNLOAD)
    (is-eq access-type ACCESS-TYPE-EXPORT)
  )
)

;; Check if status is valid
(define-read-only (is-valid-status (status uint))
  (or
    (is-eq status STATUS-REQUESTED)
    (is-eq status STATUS-APPROVED)
    (is-eq status STATUS-DENIED)
    (is-eq status STATUS-COMPLETED)
    (is-eq status STATUS-FAILED)
  )
)

;; Get access type name
(define-read-only (get-access-type-name (access-type uint))
  (if (is-eq access-type ACCESS-TYPE-READ)
    (some "Read")
    (if (is-eq access-type ACCESS-TYPE-WRITE)
      (some "Write")
      (if (is-eq access-type ACCESS-TYPE-SHARE)
        (some "Share")
        (if (is-eq access-type ACCESS-TYPE-DOWNLOAD)
          (some "Download")
          (if (is-eq access-type ACCESS-TYPE-EXPORT)
            (some "Export")
            none
          )
        )
      )
    )
  )
)

;; Get status name
(define-read-only (get-status-name (status uint))
  (if (is-eq status STATUS-REQUESTED)
    (some "Requested")
    (if (is-eq status STATUS-APPROVED)
      (some "Approved")
      (if (is-eq status STATUS-DENIED)
        (some "Denied")
        (if (is-eq status STATUS-COMPLETED)
          (some "Completed")
          (if (is-eq status STATUS-FAILED)
            (some "Failed")
            none
          )
        )
      )
    )
  )
)

