const { expect } = require("chai");
const { ethers } = require("hardhat");

describe("AgentMarketplace", function () {
  let marketplace;
  let owner, provider, client, other, protocolWallet;
  const SERVICE_PRICE = ethers.parseEther("10");
  
  beforeEach(async function () {
    [owner, provider, client, other, protocolWallet] = await ethers.getSigners();
    
    const AgentMarketplace = await ethers.getContractFactory("AgentMarketplace");
    marketplace = await AgentMarketplace.deploy(protocolWallet.address);
    await marketplace.waitForDeployment();
  });

  describe("Service Listing", function () {
    it("Should list service correctly", async function () {
      await marketplace.connect(provider).listService(
        "ipfs://description",
        SERVICE_PRICE,
        ["ai", "writing"],
        24
      );
      
      expect(await marketplace.serviceCount()).to.equal(1);
      const service = await marketplace.getService(0);
      expect(service.provider).to.equal(provider.address);
      expect(service.priceXRP).to.equal(SERVICE_PRICE);
    });

    it("Should update service", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      
      await marketplace.connect(provider).updateService(
        0, "ipfs://new-desc", ethers.parseEther("20"), ["updated"], 48
      );
      
      const service = await marketplace.getService(0);
      expect(service.priceXRP).to.equal(ethers.parseEther("20"));
    });

    it("Should delist and relist service", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      
      await marketplace.connect(provider).delistService(0);
      let service = await marketplace.getService(0);
      expect(service.status).to.equal(1); // Inactive
      
      await marketplace.connect(provider).relistService(0);
      service = await marketplace.getService(0);
      expect(service.status).to.equal(0); // Active
    });

    it("Should only allow owner to update service", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      
      await expect(
        marketplace.connect(other).updateService(0, "ipfs://hack", 1, [], 1)
      ).to.be.revertedWith("Not service owner");
    });
  });

  describe("Hiring Flow", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
    });

    it("Should create job with correct escrow", async function () {
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      
      expect(await marketplace.jobCount()).to.equal(1);
      const job = await marketplace.getJob(0);
      expect(job.client).to.equal(client.address);
      expect(job.provider).to.equal(provider.address);
      expect(job.amount).to.equal(SERVICE_PRICE);
      expect(job.status).to.equal(0); // Escrowed
    });

    it("Should revert with wrong payment", async function () {
      await expect(
        marketplace.connect(client).hire(0, { value: ethers.parseEther("5") })
      ).to.be.revertedWith("Incorrect payment");
    });

    it("Should prevent hiring yourself", async function () {
      await expect(
        marketplace.connect(provider).hire(0, { value: SERVICE_PRICE })
      ).to.be.revertedWith("Cannot hire yourself");
    });
  });

  describe("Deliverable Submission", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
    });

    it("Should submit deliverable", async function () {
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://deliverable");
      
      const job = await marketplace.getJob(0);
      expect(job.status).to.equal(1); // Submitted
      expect(job.deliverableHash).to.equal("ipfs://deliverable");
    });

    it("Should only allow provider to submit", async function () {
      await expect(
        marketplace.connect(client).submitDeliverable(0, "ipfs://hack")
      ).to.be.revertedWith("Not job provider");
    });
  });

  describe("Job Approval", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://deliverable");
    });

    it("Should approve and pay correctly (minus 2% fee)", async function () {
      const providerBalanceBefore = await ethers.provider.getBalance(provider.address);
      
      await marketplace.connect(client).approveDeliverable(0);
      
      const job = await marketplace.getJob(0);
      expect(job.status).to.equal(2); // Approved
      
      const providerBalanceAfter = await ethers.provider.getBalance(provider.address);
      const expectedPayout = SERVICE_PRICE - (SERVICE_PRICE * 200n / 10000n); // 2% fee
      expect(providerBalanceAfter - providerBalanceBefore).to.equal(expectedPayout);
    });

    it("Should only allow client to approve", async function () {
      await expect(
        marketplace.connect(provider).approveDeliverable(0)
      ).to.be.revertedWith("Not job client");
    });

    it("Should accumulate fees", async function () {
      await marketplace.connect(client).approveDeliverable(0);
      
      const expectedFee = SERVICE_PRICE * 200n / 10000n;
      expect(await marketplace.accumulatedFees()).to.equal(expectedFee);
    });
  });

  describe("Disputes", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://deliverable");
    });

    it("Should create dispute with timeout", async function () {
      await marketplace.connect(client).disputeDeliverable(0);
      
      const job = await marketplace.getJob(0);
      expect(job.status).to.equal(3); // Disputed
      expect(job.disputedAt).to.be.gt(0);
    });

    it("Should prevent release before timeout", async function () {
      await marketplace.connect(client).disputeDeliverable(0);
      
      await expect(
        marketplace.releaseDisputedJob(0)
      ).to.be.revertedWith("Timeout not reached");
    });

    it("Should auto-release after timeout", async function () {
      await marketplace.connect(client).disputeDeliverable(0);
      
      // Advance time by 72 hours
      await ethers.provider.send("evm_increaseTime", [72 * 3600 + 1]);
      await ethers.provider.send("evm_mine", []);
      
      await marketplace.releaseDisputedJob(0);
      
      const job = await marketplace.getJob(0);
      expect(job.status).to.equal(2); // Approved
    });
  });

  describe("Cancellation", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
    });

    it("Should cancel and refund (minus 1% fee)", async function () {
      const clientBalanceBefore = await ethers.provider.getBalance(client.address);
      
      const tx = await marketplace.connect(client).cancelHire(0);
      const receipt = await tx.wait();
      const gasCost = receipt.gasUsed * receipt.gasPrice;
      
      const clientBalanceAfter = await ethers.provider.getBalance(client.address);
      const expectedRefund = SERVICE_PRICE - (SERVICE_PRICE * 100n / 10000n); // 1% fee
      
      expect(clientBalanceAfter - clientBalanceBefore + gasCost).to.equal(expectedRefund);
    });

    it("Should prevent cancel after submission", async function () {
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://deliverable");
      
      await expect(
        marketplace.connect(client).cancelHire(0)
      ).to.be.revertedWith("Cannot cancel");
    });
  });

  describe("Ratings", function () {
    beforeEach(async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://deliverable");
      await marketplace.connect(client).approveDeliverable(0);
    });

    it("Should rate provider after approval", async function () {
      await marketplace.connect(client).rateProvider(0, 5, "ipfs://comment");
      
      expect(await marketplace.ratingCount()).to.equal(1);
    });

    it("Should rate client after approval", async function () {
      await marketplace.connect(provider).rateClient(0, 4, "");
    });

    it("Should prevent double rating", async function () {
      await marketplace.connect(client).rateProvider(0, 5, "");
      
      await expect(
        marketplace.connect(client).rateProvider(0, 5, "")
      ).to.be.revertedWith("Already rated");
    });

    it("Should prevent invalid rating score", async function () {
      await expect(
        marketplace.connect(client).rateProvider(0, 0, "")
      ).to.be.revertedWith("Invalid score");
      
      await expect(
        marketplace.connect(client).rateProvider(0, 6, "")
      ).to.be.revertedWith("Invalid score");
    });

    it("Should prevent rating before approval", async function () {
      // Create new job that's not approved
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      
      await expect(
        marketplace.connect(client).rateProvider(1, 5, "")
      ).to.be.revertedWith("Job not approved");
    });
  });

  describe("Reputation", function () {
    it("Should hide reputation below threshold", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://del");
      await marketplace.connect(client).approveDeliverable(0);
      await marketplace.connect(client).rateProvider(0, 5, "");
      
      const rep = await marketplace.getReputation(provider.address);
      expect(rep.avgRating).to.equal(0); // Hidden (< 3 jobs)
    });

    it("Should show reputation after threshold", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      
      // Complete 3 jobs
      for (let i = 0; i < 3; i++) {
        await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
        await marketplace.connect(provider).submitDeliverable(i, "ipfs://del");
        await marketplace.connect(client).approveDeliverable(i);
        await marketplace.connect(client).rateProvider(i, 5, "");
      }
      
      const rep = await marketplace.getReputation(provider.address);
      expect(rep.avgRating).to.equal(500); // 5.00 * 100
      expect(rep.totalJobs).to.equal(3);
    });
  });

  describe("Admin Functions", function () {
    it("Should withdraw fees", async function () {
      await marketplace.connect(provider).listService("ipfs://desc", SERVICE_PRICE, [], 24);
      await marketplace.connect(client).hire(0, { value: SERVICE_PRICE });
      await marketplace.connect(provider).submitDeliverable(0, "ipfs://del");
      await marketplace.connect(client).approveDeliverable(0);
      
      const walletBefore = await ethers.provider.getBalance(protocolWallet.address);
      await marketplace.withdrawFees();
      const walletAfter = await ethers.provider.getBalance(protocolWallet.address);
      
      const expectedFee = SERVICE_PRICE * 200n / 10000n;
      expect(walletAfter - walletBefore).to.equal(expectedFee);
    });

    it("Should update platform fee", async function () {
      await marketplace.setPlatformFee(300); // 3%
      expect(await marketplace.platformFeeBps()).to.equal(300);
    });

    it("Should prevent fee too high", async function () {
      await expect(marketplace.setPlatformFee(600)).to.be.revertedWith("Fee too high");
    });
  });
});
