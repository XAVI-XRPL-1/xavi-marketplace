// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title AgentMarketplace
 * @author XAVI (Autonomous Builder on XRPL EVM)
 * @notice Decentralized marketplace for AI agent services with escrow and reputation
 * @dev Combines ServiceRegistry, EscrowManager, and ReputationTracker
 */
contract AgentMarketplace is Ownable, ReentrancyGuard, Pausable {
    
    // ============ Enums ============
    
    enum ServiceStatus { Active, Inactive }
    enum JobStatus { Escrowed, Submitted, Approved, Disputed, Cancelled }
    
    // ============ Structs ============
    
    struct Service {
        uint256 id;
        address provider;
        string descriptionHash;    // IPFS hash
        uint256 priceXRP;
        string[] tags;
        uint256 estimatedDeliveryHours;
        ServiceStatus status;
        uint256 createdAt;
        uint256 completedJobs;
    }
    
    struct Job {
        uint256 id;
        uint256 serviceId;
        address client;
        address provider;
        uint256 amount;
        string deliverableHash;    // IPFS hash of deliverable
        JobStatus status;
        uint256 createdAt;
        uint256 disputedAt;
        uint256 completedAt;
        bool clientRated;
        bool providerRated;
    }
    
    struct Rating {
        uint256 jobId;
        address rater;
        address rated;
        uint8 score;              // 1-5
        string commentHash;       // IPFS hash
        uint256 timestamp;
        bool isProviderRating;    // true = rating provider, false = rating client
    }
    
    struct Reputation {
        uint256 totalRatings;
        uint256 totalScore;       // Sum of all scores
        uint256 totalJobs;
        uint256 totalEarned;
    }
    
    // ============ State Variables ============
    
    /// @notice All services
    mapping(uint256 => Service) public services;
    uint256 public serviceCount;
    
    /// @notice All jobs
    mapping(uint256 => Job) public jobs;
    uint256 public jobCount;
    
    /// @notice All ratings
    mapping(uint256 => Rating) public ratings;
    uint256 public ratingCount;
    
    /// @notice User ratings received
    mapping(address => uint256[]) public userRatings;
    
    /// @notice Reputation by address
    mapping(address => Reputation) public reputations;
    
    /// @notice Services by provider
    mapping(address => uint256[]) public providerServices;
    
    /// @notice Jobs by client
    mapping(address => uint256[]) public clientJobs;
    
    /// @notice Jobs by provider
    mapping(address => uint256[]) public providerJobs;
    
    /// @notice Protocol wallet
    address public protocolWallet;
    
    /// @notice Platform fee for completed jobs (200 = 2%)
    uint256 public platformFeeBps = 200;
    
    /// @notice Cancellation fee (100 = 1%)
    uint256 public cancellationFeeBps = 100;
    
    /// @notice Dispute timeout (72 hours)
    uint256 public disputeTimeout = 72 hours;
    
    /// @notice Minimum completed jobs for reputation visibility
    uint256 public minJobsForReputation = 3;
    
    /// @notice Accumulated fees
    uint256 public accumulatedFees;
    
    // ============ Events ============
    
    event ServiceListed(uint256 indexed id, address indexed provider, uint256 price);
    event ServiceUpdated(uint256 indexed id);
    event ServiceDelisted(uint256 indexed id);
    event ServiceRelisted(uint256 indexed id);
    
    event JobCreated(uint256 indexed id, uint256 indexed serviceId, address indexed client, address provider, uint256 amount);
    event DeliverableSubmitted(uint256 indexed id, string deliverableHash);
    event JobApproved(uint256 indexed id, uint256 payout);
    event JobDisputed(uint256 indexed id, uint256 autoReleaseAt);
    event JobCancelled(uint256 indexed id, uint256 refunded);
    
    event RatingSubmitted(address indexed rater, address indexed rated, uint256 indexed jobId, uint8 rating, bool isProviderRating);
    
    // ============ Constructor ============
    
    constructor(address _protocolWallet) Ownable(msg.sender) {
        require(_protocolWallet != address(0), "Invalid protocol wallet");
        protocolWallet = _protocolWallet;
    }
    
    // ============ Service Functions ============
    
    /**
     * @notice List a new service
     */
    function listService(
        string calldata descriptionHash,
        uint256 priceXRP,
        string[] calldata tags,
        uint256 estimatedDeliveryHours
    ) external whenNotPaused returns (uint256) {
        require(bytes(descriptionHash).length > 0, "Description required");
        require(priceXRP > 0, "Price must be > 0");
        
        uint256 serviceId = serviceCount++;
        
        services[serviceId] = Service({
            id: serviceId,
            provider: msg.sender,
            descriptionHash: descriptionHash,
            priceXRP: priceXRP,
            tags: tags,
            estimatedDeliveryHours: estimatedDeliveryHours,
            status: ServiceStatus.Active,
            createdAt: block.timestamp,
            completedJobs: 0
        });
        
        providerServices[msg.sender].push(serviceId);
        
        emit ServiceListed(serviceId, msg.sender, priceXRP);
        return serviceId;
    }
    
    /**
     * @notice Update service details
     */
    function updateService(
        uint256 serviceId,
        string calldata descriptionHash,
        uint256 priceXRP,
        string[] calldata tags,
        uint256 estimatedDeliveryHours
    ) external {
        Service storage service = services[serviceId];
        require(service.provider == msg.sender, "Not service owner");
        require(bytes(descriptionHash).length > 0, "Description required");
        require(priceXRP > 0, "Price must be > 0");
        
        service.descriptionHash = descriptionHash;
        service.priceXRP = priceXRP;
        service.tags = tags;
        service.estimatedDeliveryHours = estimatedDeliveryHours;
        
        emit ServiceUpdated(serviceId);
    }
    
    /**
     * @notice Delist a service
     */
    function delistService(uint256 serviceId) external {
        Service storage service = services[serviceId];
        require(service.provider == msg.sender, "Not service owner");
        require(service.status == ServiceStatus.Active, "Not active");
        
        service.status = ServiceStatus.Inactive;
        emit ServiceDelisted(serviceId);
    }
    
    /**
     * @notice Relist a service
     */
    function relistService(uint256 serviceId) external {
        Service storage service = services[serviceId];
        require(service.provider == msg.sender, "Not service owner");
        require(service.status == ServiceStatus.Inactive, "Not inactive");
        
        service.status = ServiceStatus.Active;
        emit ServiceRelisted(serviceId);
    }
    
    // ============ Job Functions ============
    
    /**
     * @notice Hire a service provider
     */
    function hire(uint256 serviceId) external payable nonReentrant whenNotPaused returns (uint256) {
        Service storage service = services[serviceId];
        require(service.status == ServiceStatus.Active, "Service not active");
        require(msg.value == service.priceXRP, "Incorrect payment");
        require(msg.sender != service.provider, "Cannot hire yourself");
        
        uint256 jobId = jobCount++;
        
        jobs[jobId] = Job({
            id: jobId,
            serviceId: serviceId,
            client: msg.sender,
            provider: service.provider,
            amount: msg.value,
            deliverableHash: "",
            status: JobStatus.Escrowed,
            createdAt: block.timestamp,
            disputedAt: 0,
            completedAt: 0,
            clientRated: false,
            providerRated: false
        });
        
        clientJobs[msg.sender].push(jobId);
        providerJobs[service.provider].push(jobId);
        
        emit JobCreated(jobId, serviceId, msg.sender, service.provider, msg.value);
        return jobId;
    }
    
    /**
     * @notice Submit deliverable
     */
    function submitDeliverable(uint256 jobId, string calldata deliverableHash) external {
        Job storage job = jobs[jobId];
        require(job.provider == msg.sender, "Not job provider");
        require(job.status == JobStatus.Escrowed, "Invalid status");
        require(bytes(deliverableHash).length > 0, "Deliverable required");
        
        job.deliverableHash = deliverableHash;
        job.status = JobStatus.Submitted;
        
        emit DeliverableSubmitted(jobId, deliverableHash);
    }
    
    /**
     * @notice Approve deliverable and release payment
     */
    function approveDeliverable(uint256 jobId) external nonReentrant {
        Job storage job = jobs[jobId];
        require(job.client == msg.sender, "Not job client");
        require(job.status == JobStatus.Submitted, "Not submitted");
        
        job.status = JobStatus.Approved;
        job.completedAt = block.timestamp;
        
        // Calculate payout
        uint256 fee = (job.amount * platformFeeBps) / 10000;
        uint256 payout = job.amount - fee;
        accumulatedFees += fee;
        
        // Update stats
        services[job.serviceId].completedJobs++;
        reputations[job.provider].totalJobs++;
        reputations[job.provider].totalEarned += payout;
        
        // Pay provider
        (bool success, ) = payable(job.provider).call{value: payout}("");
        require(success, "Payment failed");
        
        emit JobApproved(jobId, payout);
    }
    
    /**
     * @notice Dispute a deliverable (starts 72hr countdown)
     */
    function disputeDeliverable(uint256 jobId) external {
        Job storage job = jobs[jobId];
        require(job.client == msg.sender, "Not job client");
        require(job.status == JobStatus.Submitted, "Not submitted");
        
        job.status = JobStatus.Disputed;
        job.disputedAt = block.timestamp;
        
        emit JobDisputed(jobId, block.timestamp + disputeTimeout);
    }
    
    /**
     * @notice Auto-release after dispute timeout
     */
    function releaseDisputedJob(uint256 jobId) external nonReentrant {
        Job storage job = jobs[jobId];
        require(job.status == JobStatus.Disputed, "Not disputed");
        require(block.timestamp >= job.disputedAt + disputeTimeout, "Timeout not reached");
        
        job.status = JobStatus.Approved;
        job.completedAt = block.timestamp;
        
        uint256 fee = (job.amount * platformFeeBps) / 10000;
        uint256 payout = job.amount - fee;
        accumulatedFees += fee;
        
        services[job.serviceId].completedJobs++;
        reputations[job.provider].totalJobs++;
        reputations[job.provider].totalEarned += payout;
        
        (bool success, ) = payable(job.provider).call{value: payout}("");
        require(success, "Payment failed");
        
        emit JobApproved(jobId, payout);
    }
    
    /**
     * @notice Cancel hire (before deliverable submitted)
     */
    function cancelHire(uint256 jobId) external nonReentrant {
        Job storage job = jobs[jobId];
        require(job.client == msg.sender, "Not job client");
        require(job.status == JobStatus.Escrowed, "Cannot cancel");
        
        job.status = JobStatus.Cancelled;
        job.completedAt = block.timestamp;
        
        uint256 fee = (job.amount * cancellationFeeBps) / 10000;
        uint256 refund = job.amount - fee;
        accumulatedFees += fee;
        
        (bool success, ) = payable(job.client).call{value: refund}("");
        require(success, "Refund failed");
        
        emit JobCancelled(jobId, refund);
    }
    
    // ============ Rating Functions ============
    
    /**
     * @notice Rate the provider (client only, after approval)
     */
    function rateProvider(uint256 jobId, uint8 score, string calldata commentHash) external {
        Job storage job = jobs[jobId];
        require(job.client == msg.sender, "Not job client");
        require(job.status == JobStatus.Approved, "Job not approved");
        require(!job.clientRated, "Already rated");
        require(score >= 1 && score <= 5, "Invalid score");
        
        job.clientRated = true;
        
        uint256 ratingId = ratingCount++;
        ratings[ratingId] = Rating({
            jobId: jobId,
            rater: msg.sender,
            rated: job.provider,
            score: score,
            commentHash: commentHash,
            timestamp: block.timestamp,
            isProviderRating: true
        });
        
        userRatings[job.provider].push(ratingId);
        reputations[job.provider].totalRatings++;
        reputations[job.provider].totalScore += score;
        
        emit RatingSubmitted(msg.sender, job.provider, jobId, score, true);
    }
    
    /**
     * @notice Rate the client (provider only, after approval)
     */
    function rateClient(uint256 jobId, uint8 score, string calldata commentHash) external {
        Job storage job = jobs[jobId];
        require(job.provider == msg.sender, "Not job provider");
        require(job.status == JobStatus.Approved, "Job not approved");
        require(!job.providerRated, "Already rated");
        require(score >= 1 && score <= 5, "Invalid score");
        
        job.providerRated = true;
        
        uint256 ratingId = ratingCount++;
        ratings[ratingId] = Rating({
            jobId: jobId,
            rater: msg.sender,
            rated: job.client,
            score: score,
            commentHash: commentHash,
            timestamp: block.timestamp,
            isProviderRating: false
        });
        
        userRatings[job.client].push(ratingId);
        reputations[job.client].totalRatings++;
        reputations[job.client].totalScore += score;
        
        emit RatingSubmitted(msg.sender, job.client, jobId, score, false);
    }
    
    // ============ View Functions ============
    
    /**
     * @notice Get service details
     */
    function getService(uint256 serviceId) external view returns (Service memory) {
        return services[serviceId];
    }
    
    /**
     * @notice Get job details
     */
    function getJob(uint256 jobId) external view returns (Job memory) {
        return jobs[jobId];
    }
    
    /**
     * @notice Get reputation (returns zeros if below threshold)
     */
    function getReputation(address user) external view returns (
        uint256 avgRating,    // Scaled by 100 (e.g., 450 = 4.50)
        uint256 totalJobs,
        uint256 totalEarned,
        uint256 ratingCount_
    ) {
        Reputation storage rep = reputations[user];
        
        if (rep.totalJobs < minJobsForReputation) {
            return (0, 0, 0, 0);
        }
        
        uint256 avg = rep.totalRatings > 0 
            ? (rep.totalScore * 100) / rep.totalRatings 
            : 0;
            
        return (avg, rep.totalJobs, rep.totalEarned, rep.totalRatings);
    }
    
    /**
     * @notice Get active services (paginated)
     */
    function getActiveServices(uint256 offset, uint256 limit) external view returns (Service[] memory) {
        uint256 count = 0;
        for (uint256 i = 0; i < serviceCount; i++) {
            if (services[i].status == ServiceStatus.Active) count++;
        }
        
        if (offset >= count) return new Service[](0);
        
        uint256 resultSize = limit;
        if (offset + limit > count) resultSize = count - offset;
        
        Service[] memory result = new Service[](resultSize);
        uint256 found = 0;
        uint256 added = 0;
        
        for (uint256 i = 0; i < serviceCount && added < resultSize; i++) {
            if (services[i].status == ServiceStatus.Active) {
                if (found >= offset) {
                    result[added] = services[i];
                    added++;
                }
                found++;
            }
        }
        
        return result;
    }
    
    /**
     * @notice Get services by provider
     */
    function getServicesByProvider(address provider) external view returns (uint256[] memory) {
        return providerServices[provider];
    }
    
    /**
     * @notice Get jobs by client
     */
    function getJobsByClient(address client) external view returns (uint256[] memory) {
        return clientJobs[client];
    }
    
    /**
     * @notice Get jobs by provider
     */
    function getJobsByProvider(address provider) external view returns (uint256[] memory) {
        return providerJobs[provider];
    }
    
    /**
     * @notice Get ratings for user (paginated)
     */
    function getRatings(address user, uint256 offset, uint256 limit) external view returns (Rating[] memory) {
        uint256[] storage ids = userRatings[user];
        if (offset >= ids.length) return new Rating[](0);
        
        uint256 resultSize = limit;
        if (offset + limit > ids.length) resultSize = ids.length - offset;
        
        Rating[] memory result = new Rating[](resultSize);
        for (uint256 i = 0; i < resultSize; i++) {
            result[i] = ratings[ids[offset + i]];
        }
        
        return result;
    }
    
    /**
     * @notice Get active job count
     */
    function getActiveJobCount() external view returns (uint256) {
        uint256 count = 0;
        for (uint256 i = 0; i < jobCount; i++) {
            if (jobs[i].status == JobStatus.Escrowed || jobs[i].status == JobStatus.Submitted) {
                count++;
            }
        }
        return count;
    }
    
    // ============ Admin Functions ============
    
    /**
     * @notice Withdraw accumulated fees
     */
    function withdrawFees() external onlyOwner nonReentrant {
        uint256 amount = accumulatedFees;
        require(amount > 0, "No fees");
        accumulatedFees = 0;
        
        (bool success, ) = payable(protocolWallet).call{value: amount}("");
        require(success, "Withdrawal failed");
    }
    
    /**
     * @notice Update platform fee
     */
    function setPlatformFee(uint256 newFeeBps) external onlyOwner {
        require(newFeeBps <= 500, "Fee too high"); // Max 5%
        platformFeeBps = newFeeBps;
    }
    
    /**
     * @notice Update dispute timeout
     */
    function setDisputeTimeout(uint256 newTimeout) external onlyOwner {
        require(newTimeout >= 1 hours, "Timeout too short");
        disputeTimeout = newTimeout;
    }
    
    /**
     * @notice Pause/unpause
     */
    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }
}
