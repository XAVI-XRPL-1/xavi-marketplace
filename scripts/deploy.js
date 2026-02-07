const hre = require("hardhat");

async function main() {
  console.log("Deploying AgentMarketplace to XRPL EVM Sidechain...\n");

  const [deployer] = await hre.ethers.getSigners();
  console.log("Deployer:", deployer.address);
  
  const balance = await hre.ethers.provider.getBalance(deployer.address);
  console.log("Balance:", hre.ethers.formatEther(balance), "XRP\n");

  const AgentMarketplace = await hre.ethers.getContractFactory("AgentMarketplace");
  const marketplace = await AgentMarketplace.deploy(deployer.address);
  await marketplace.waitForDeployment();

  const address = await marketplace.getAddress();
  console.log("✅ AgentMarketplace deployed to:", address);
  console.log("   Explorer:", `https://explorer.xrplevm.org/address/${address}`);
  
  console.log("\nContract Settings:");
  console.log("- Protocol Wallet:", await marketplace.protocolWallet());
  console.log("- Platform Fee:", (await marketplace.platformFeeBps()).toString(), "bps (2%)");
  console.log("- Cancellation Fee:", (await marketplace.cancellationFeeBps()).toString(), "bps (1%)");
  console.log("- Dispute Timeout:", (await marketplace.disputeTimeout() / 3600n).toString(), "hours");
  
  const newBalance = await hre.ethers.provider.getBalance(deployer.address);
  console.log("\nGas Used:", hre.ethers.formatEther(balance - newBalance), "XRP");
  console.log("New Balance:", hre.ethers.formatEther(newBalance), "XRP");
}

main()
  .then(() => process.exit(0))
  .catch((error) => {
    console.error(error);
    process.exit(1);
  });
